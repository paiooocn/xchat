import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/state/app_state.dart';

import 'sidebar_tab_test.dart' show buildState, pumpHome;

const _hiddenBody = 'PRIVATE_OVERVIEW_FIXTURE_MESSAGE_ONLY';
const _hiddenConstraints = 'PRIVATE_OVERVIEW_FIXTURE_CONSTRAINTS_ONLY';
const _hiddenReasoning = 'PRIVATE_OVERVIEW_FIXTURE_REASONING_ONLY';
const _model = 'overview-model-fixture';
const _capability = 'skill:deep-research';

WorkTask _task(AgentStore db, String id) =>
    db.tasks.singleWhere((task) => task.id == id);

Future<void> _start(AgentStore db, String id, String run) async {
  final started = await db.start(_task(db, id), run);
  expect(started?.status, WorkStatus.running);
}

Future<void> _record(
  AgentStore db,
  String sessionId, {
  String content = _hiddenBody,
}) async {
  final session = await db.read(sessionId);
  session.model = _model;
  session.provider = 'overview-provider-fixture';
  session.messages.add(
    SessionMessage(
      role: MessageRole.assistant,
      content: content,
      reasoning: _hiddenReasoning,
    ),
  );
  await db.write(session);
}

class _WideFixture {
  _WideFixture(this.app);
  final AppState app;
  AgentStore get db => app.agent.store!;
  late String project, otherProject, news, approval, blocker, waiting;
  late String oldWork, activeWork, child, oldGlobal;
  final release = Completer<void>();
  Future<void>? _holder;
  Future<void>? _waiter;

  Future<void> prepare() async {
    await app.agent.ready.timeout(const Duration(seconds: 10));
    project = await db.createManagedProject('全貌主项目');
    otherProject = await db.createManagedProject('全貌其他项目');
    news = await db.createTask(
      project,
      '搜索今日 AI 要闻',
      constraints: _hiddenConstraints,
      kind: 'work',
    );
    oldWork = _task(db, news).sessionId;
    await _start(db, news, 'news-run');
    await db.recordPhase(
      news,
      'news-run',
      '资料核验阶段',
      [_capability, 'web_search'],
      source: '测试规划',
      selection: {
        'planner': [_capability],
        'needs': ['discover_sources'],
        'derived': {'web_search': _capability},
        'missingOperations': <String>[],
      },
    );
    await db.recordCapabilityEvidence(news, 'news-run', [_capability]);
    await _record(db, oldWork);
    child = await db.child(news, runId: 'news-run');
    await _record(db, child, content: '子会话独有正文');
    activeWork = await db.continueSession(oldWork, '接续工作场次');
    await db.transition(
      news,
      WorkStatus.running,
      WorkStatus.interrupted,
      'news-run',
    );
    approval = await db.createTask(project, '待审批的独立任务');
    await _start(db, approval, 'approval-run');
    await db.transition(
      approval,
      WorkStatus.running,
      WorkStatus.waitingApproval,
      'approval-run',
    );

    oldGlobal = db.global;
    await _record(db, oldGlobal, content: '历史统筹独有正文');
    await db.continueSession(oldGlobal, '接续统筹');

    blocker = await db.createTask(otherProject, '占用中的任务');
    waiting = await db.createTask(otherProject, '资源阻塞任务');
    await _start(db, blocker, 'blocker-run');
    await _start(db, waiting, 'waiting-run');

    // Real lock queue. The work/task registry stays durable running while
    // the currently displayed status is waitingResource.
    final manager = app.agent.manager!;
    final root = db.projects.singleWhere((x) => x.id == otherProject).root;
    final entered = Completer<void>();
    _holder = manager.resources.use<void>(
      root,
      () async {
        entered.complete();
        await release.future;
      },
      owner: blocker,
      write: true,
    );
    await entered.future.timeout(const Duration(seconds: 5));
    _waiter = manager.resources.use<void>(root, () async {}, owner: waiting);
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (manager.resources.waitingFor(waiting) == null) {
      if (DateTime.now().isAfter(deadline)) fail('资源队列未进入等待状态');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(
      manager.visibleStatus(_task(db, waiting)),
      WorkStatus.waitingResource,
    );
    expect(manager.resources.waitingFor(waiting)!.owners, [blocker]);
    app.agent.refresh();
  }

  Future<void> releaseResources() async {
    if (!release.isCompleted) release.complete();
    await Future.wait([
      ?_holder,
      ?_waiter,
    ]).timeout(const Duration(seconds: 5));
  }
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 180; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  fail('未找到 $finder');
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _waitFor(tester, finder);
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pump();
}

Finder _contains(String text) => find.textContaining(text, findRichText: true);

Future<void> _openFromHome(
  WidgetTester tester,
  AppState app, {
  bool narrow = false,
}) async {
  await pumpHome(tester, app);
  if (narrow) {
    tester.view.physicalSize = const Size(390, 800);
    await tester.pumpAndSettle();
  } else {
    tester.view.physicalSize = const Size(1400, 1550);
    await tester.pumpAndSettle();
  }
  await _tap(tester, find.text('会话').last);
  if (narrow && _key('agent-overview-entry-thread').evaluate().isEmpty) {
    // The first mobile click leaves Home for chat; the second toggles work mode.
    await _tap(tester, find.text('会话').last);
  }
  await _tap(
    tester,
    _key(
      narrow ? 'agent-overview-entry-thread' : 'agent-overview-entry-sidebar',
    ),
  );
  await _waitFor(tester, _key('agent-overview-page'));
  await tester.pump(const Duration(milliseconds: 350));
  expect(
    find.descendant(
      of: _key('agent-overview-page'),
      matching: find.text('智能体全貌'),
    ),
    findsOneWidget,
  );
}

Future<void> _cleanup(WidgetTester tester, AppState app) async {
  await tester.pumpWidget(const SizedBox.shrink());
  app.dispose();
  // buildState owns this isolated root; no user data is touched.
  await tester.runAsync(
    () => Directory(app.paths.root).delete(recursive: true),
  );
}

Finder _key(String value) => find.byKey(ValueKey(value));
Finder _node(String type, String id) => _key('overview-node-$type:$id');

Finder _inNode(Finder row, String text) =>
    find.descendant(of: row, matching: _contains(text));

Finder _metric(String filter, int count) => find.descendant(
  of: _key('overview-metric-$filter'),
  matching: find.text('$count'),
);

Finder _treeScrollable() => find
    .descendant(
      of: find.descendant(
        of: _key('agent-overview-page'),
        matching: find.byType(CustomScrollView),
      ),
      matching: find.byType(Scrollable),
    )
    .first;

// The tree is a real lazily-built SliverList. Small-screen test rows may only
// be constructed after scrolling, even when their ancestors are expanded.
Future<void> _revealTree(WidgetTester tester, Finder finder) async {
  await tester.pump(const Duration(milliseconds: 100));
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      160,
      scrollable: _treeScrollable(),
      maxScrolls: 10,
    );
  } else {
    await tester.ensureVisible(finder);
  }
}

Future<void> _search(WidgetTester tester, String query) async {
  final input = _key('overview-search');
  if (input.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      input,
      -160,
      scrollable: _treeScrollable(),
      maxScrolls: 10,
    );
  }
  await _waitFor(tester, input);
  await tester.ensureVisible(input);
  await tester.enterText(input, query);
  await tester.pump();
  // Search can asynchronously load safe session metadata by model. Drain
  // real I/O between frames, never wait inside the fake-clock zone.
  for (var i = 0; i < 15; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
}

void main() => registerDesktopOverviewTest();

// These tests use the real serialized AgentStore and widget fake clocks.
// Each entrypoint runs one case in its own Flutter test isolate so a lock
// Future created by the previous fake clock cannot strand another fixture.
void registerDesktopOverviewTest() {
  testWidgets(
    'desktop Home opens live overview: hierarchy, waiting reasons, filters, records and location',
    (tester) async {
      final app = (await tester.runAsync(buildState))!;
      final fixture = (await tester.runAsync(() async => _WideFixture(app)))!;
      try {
        await tester.runAsync(
          () => fixture.prepare().timeout(const Duration(seconds: 20)),
        );
        await _openFromHome(tester, app);
        expect(_metric('all', 4), findsOneWidget);
        expect(_metric('active', 1), findsOneWidget);
        expect(_metric('waiting', 2), findsOneWidget);
        expect(_metric('completed', 0), findsOneWidget);
        expect(_metric('issues', 1), findsOneWidget);
        expect(_metric('unread', 0), findsOneWidget);
        expect(find.text('8 个会话 · 0 条待处理要求'), findsOneWidget);
        await _tap(tester, _key('overview-expand-all'));

        final news = _node('task', fixture.news);
        final approval = _node('task', fixture.approval);
        final blocked = _node('task', fixture.waiting);
        final oldWork = _node('session', fixture.oldWork);
        final child = _node('session', fixture.child);
        final activeWork = _node('session', fixture.activeWork);
        expect(_node('project', fixture.project), findsOneWidget);
        await _waitFor(tester, approval);
        expect(_inNode(approval, '等待审批'), findsWidgets);
        await _waitFor(tester, news);
        expect(_inNode(news, '缺少必要联网检索/读取证据'), findsWidgets);
        await _waitFor(tester, child);
        expect(oldWork, findsOneWidget);
        expect(activeWork, findsOneWidget);
        expect(
          tester.getTopLeft(child).dx,
          greaterThan(tester.getTopLeft(oldWork).dx),
        );
        expect(
          tester.getTopLeft(activeWork).dx,
          greaterThan(tester.getTopLeft(oldWork).dx),
        );
        expect(_node('session', fixture.oldGlobal), findsOneWidget);
        expect(_node('session', fixture.db.global), findsOneWidget);
        expect(_contains(_hiddenBody), findsNothing);
        expect(_contains(_hiddenConstraints), findsNothing);
        expect(_contains(_hiddenReasoning), findsNothing);
        expect(_contains('子会话独有正文'), findsNothing);
        expect(_contains('历史统筹独有正文'), findsNothing);

        // A predecessor controls both its continued work segment and a child
        // delegated in the old segment: they are not flattened under a task.
        await _tap(tester, _key('overview-expand-session:${fixture.oldWork}'));
        expect(child, findsNothing);
        expect(activeWork, findsNothing);
        expect(oldWork, findsOneWidget);
        await _tap(tester, _key('overview-expand-session:${fixture.oldWork}'));
        await _waitFor(tester, child);
        expect(activeWork, findsOneWidget);

        // Search only safe metadata. Model search requires reading the actual
        // session metadata; the raw message text must not match.
        await _search(tester, _model);
        await _waitFor(tester, oldWork);
        expect(_node('project', fixture.project), findsOneWidget);
        expect(_node('project', fixture.otherProject), findsNothing);
        await _tap(tester, _key('overview-filter-history'));
        await _waitFor(tester, _node('session', fixture.oldGlobal));
        await _tap(tester, _key('overview-filter-all'));
        await _search(tester, _capability);
        await _waitFor(tester, news);
        expect(_node('project', fixture.otherProject), findsNothing);
        await _search(tester, _hiddenBody);
        expect(news, findsNothing);
        expect(oldWork, findsNothing);
        await _search(tester, '');

        // The live lock queue reports a blocker although the durable task is
        // still running. Release the real lock while the route remains open.
        await _tap(tester, _key('overview-filter-waiting'));
        await _waitFor(tester, blocked);
        expect(_inNode(blocked, '等待资源'), findsWidgets);
        expect(_inNode(blocked, '占用中的任务'), findsWidgets);
        expect(_inNode(approval, '等待审批'), findsWidgets);
        await tester.runAsync(fixture.releaseResources);
        for (var i = 0; i < 30 && blocked.evaluate().isNotEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(blocked, findsNothing);
        expect(approval, findsOneWidget);
        expect(_metric('active', 2), findsOneWidget);
        expect(_metric('waiting', 1), findsOneWidget);
        await _tap(tester, _key('overview-filter-all'));

        // Open the actual historical record. No secondary record list or
        // unrelated session contents should be disclosed.
        await _search(tester, fixture.oldWork);
        await _waitFor(tester, oldWork);
        await _tap(tester, _key('overview-record-${fixture.oldWork}'));
        await _waitFor(tester, _key('agent-record-detail-${fixture.oldWork}'));
        await _waitFor(tester, _contains(_hiddenBody));
        expect(_contains('子会话独有正文'), findsNothing);
        expect(_contains('历史统筹独有正文'), findsNothing);
        await _tap(tester, find.text('返回').last);
        await tester.pump(const Duration(milliseconds: 350));
        await _waitFor(tester, _key('agent-overview-page'));
        await _search(tester, '');

        // The page remains mounted through a durable phase receipt + status
        // update. No provider requests are made in this test.
        await _tap(tester, _key('overview-filter-issues'));
        await _waitFor(tester, news);
        expect(_inNode(news, '缺少必要联网检索/读取证据'), findsWidgets);
        await tester.runAsync(() async {
          // Resume through the real manager control API; this fixture's task
          // deliberately has no dispatch command, so no provider is contacted.
          await app.agent.manager!.control(
            _task(fixture.db, fixture.news),
            WorkStatus.queued,
          );
          await _start(fixture.db, fixture.news, 'verified-news-run');
          await fixture.db.recordPhase(
            fixture.news,
            'verified-news-run',
            '重新核查联网来源',
            [_capability, 'web_search'],
            source: '测试规划',
            selection: {
              'planner': [_capability],
              'needs': ['discover_sources'],
              'derived': {'web_search': _capability},
              'missingOperations': <String>[],
            },
          );
          // Synthetic receipt written via the real persistence API. This
          // verifies the UI's live projection, not the external search engine.
          await fixture.db.recordCapabilityEvidence(
            fixture.news,
            'verified-news-run',
            ['web_search'],
          );
          await fixture.db.transition(
            fixture.news,
            WorkStatus.running,
            WorkStatus.completed,
            'verified-news-run',
          );
          app.agent.refresh();
        });
        await _tap(tester, _key('overview-filter-completed'));
        await _waitFor(tester, news);
        expect(_inNode(news, '已完成'), findsWidgets);
        expect(_inNode(news, '缺少必要联网检索/读取证据'), findsNothing);
        expect(_metric('completed', 1), findsOneWidget);
        expect(_metric('issues', 0), findsOneWidget);
        expect(find.text('9 个会话 · 0 条待处理要求'), findsOneWidget);
        await _tap(tester, _key('overview-filter-all'));

        // Background reports remain unread while looking at the overview.
        const report = 'PRIVATE_OVERVIEW_FIXTURE_REPORT_ONLY';
        await tester.runAsync(() async {
          await fixture.db.append(
            'fixture-report',
            'system',
            report,
            projectId: fixture.project,
            taskId: fixture.news,
          );
          app.agent.refresh();
        });
        await _waitFor(tester, _metric('unread', 1));
        expect(fixture.db.unreadTaskReports, 1);
        await _tap(tester, _key('overview-filter-unread'));
        await _waitFor(tester, news);
        expect(blocked, findsNothing);
        expect(_contains(report), findsNothing);
        expect(fixture.db.unreadTaskReports, 1);
        await _tap(tester, _key('overview-filter-all'));

        await _tap(tester, _key('overview-collapse-all'));
        expect(child, findsNothing);
        expect(activeWork, findsNothing);
        await _tap(tester, _key('overview-expand-all'));
        await _waitFor(tester, approval);
        await _tap(tester, _key('overview-locate-${fixture.approval}'));
        expect(app.agent.project?.id, fixture.project);
        expect(app.agent.task?.id, fixture.approval);
        await tester.pumpAndSettle();
        expect(_key('agent-overview-page'), findsNothing);
        for (var i = 0; i < 100 && fixture.db.unreadTaskReports > 0; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.runAsync(fixture.releaseResources);
        await _cleanup(tester, app);
      }
    },
    timeout: const Timeout(Duration(seconds: 70)),
  );
}

void registerNarrowOverviewTest() {
  testWidgets(
    'narrow Home opens overview: archived projects and damaged physical session remain visible',
    (tester) async {
      final app = (await tester.runAsync(buildState))!;
      late String archivedProject,
          archivedTask,
          damagedProject,
          damagedTask,
          damagedSession;
      late File damagedFile;
      await tester.runAsync(() async {
        // Seed the real store before AgentConversation initializes. Reopening
        // through its normal startup detects the simulated damaged XML.
        final db = await AgentStore.open(app.paths);
        archivedProject = await db.createManagedProject('已归档的全貌项目');
        archivedTask = await db.createTask(archivedProject, '已取消的历史任务');
        await db.transition(
          archivedTask,
          WorkStatus.queued,
          WorkStatus.cancelled,
          'cancel-run',
        );
        final version = db.projects
            .singleWhere((x) => x.id == archivedProject)
            .version;
        await db.archiveManaged(archivedProject, expectedVersion: version);
        damagedProject = await db.createManagedProject('损坏记录项目');
        damagedTask = await db.createTask(damagedProject, '损坏记录任务');
        damagedSession = _task(db, damagedTask).sessionId;
        damagedFile = File(
          p.join(app.paths.agentsDir, db.id, 'sessions', '$damagedSession.xml'),
        );
        await damagedFile.writeAsString('<fixture-broken');
        await app.agent.ready.timeout(const Duration(seconds: 10));
        expect(app.agent.store!.damagedSessions, contains(damagedSession));
      });

      try {
        await _openFromHome(tester, app, narrow: true);
        await _search(tester, '已归档的全貌项目');
        final archive = _node('project', archivedProject);
        await _waitFor(tester, archive);
        expect(_inNode(archive, '已归档'), findsWidgets);
        await _tap(tester, _key('overview-expand-all'));
        await _revealTree(tester, _node('task', archivedTask));

        await _search(tester, '损坏记录任务');
        final broken = _node('task', damagedTask);
        await _waitFor(tester, broken);
        expect(_inNode(broken, '记录不可读'), findsWidgets);
        await _tap(tester, _key('overview-expand-all'));
        await _revealTree(tester, _node('session', damagedSession));
        await _tap(tester, _key('overview-record-$damagedSession'));
        await _waitFor(tester, _key('agent-record-detail-$damagedSession'));
        await _waitFor(tester, _contains('无法读取'));
        expect(_contains('<fixture-broken'), findsNothing);
        final bytes = await tester.runAsync(damagedFile.readAsString);
        expect(bytes, '<fixture-broken');
        expect(tester.takeException(), isNull);
      } finally {
        await _cleanup(tester, app);
      }
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
}

void registerEmptyOverviewTest() {
  testWidgets(
    'empty store still has coordinator; search with no matches is non-destructive',
    (tester) async {
      final app = (await tester.runAsync(buildState))!;
      await tester.runAsync(
        () => app.agent.ready.timeout(const Duration(seconds: 10)),
      );
      final db = app.agent.store!;
      final id = db.global;
      try {
        await _openFromHome(tester, app);
        await _waitFor(tester, _key('overview-node-coordinator'));
        await _tap(tester, _key('overview-expand-all'));
        await _waitFor(tester, _node('session', id));
        expect(db.tasks, isEmpty);
        expect(db.projects, isEmpty);
        expect(_metric('all', 0), findsOneWidget);
        expect(_contains('尚无工作任务'), findsOneWidget);
        await _search(tester, '不存在的任务');
        expect(_key('overview-node-coordinator'), findsNothing);
        expect(_contains('没有匹配的会话或任务'), findsOneWidget);
        await _search(tester, '');
        await _waitFor(tester, _key('overview-node-coordinator'));
        expect(db.global, id);
        expect(db.links.length, 1);
        expect(tester.takeException(), isNull);
      } finally {
        await _cleanup(tester, app);
      }
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
