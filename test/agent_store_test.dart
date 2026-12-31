import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/data/index_repository.dart';
import 'package:xchat/data/project_repository.dart';
import 'package:xchat/data/session_repository.dart';
import 'package:xchat/data/sync_repository.dart';
import 'package:xchat/models/agent_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppPaths paths;
  late Directory root;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('xchat_agent');
    paths = await AppPaths.init(overrideRoot: root.path);
  });
  tearDown(() => root.delete(recursive: true));
  test('batch checks every binding before creating any work session', () async {
    final db = await AgentStore.open(paths);
    final a = await db.linkProject('北区', (await root.createTemp()).path);
    final b = await db.linkProject('南区', (await root.createTemp()).path);
    final request = await db.append('msg', 'user', '分析北区；分析南区');
    await db.claim(request);
    await db.changeDirectory(b, (await root.createTemp()).path);
    final before = db.links.length;
    await expectLater(
      db.createBatch(request, [
        for (final pair in [(a, '分析北区'), (b, '分析南区')])
          {
            'projectId': pair.$1,
            'text': pair.$2,
            'goal': '分析',
            'kind': 'project',
            'capabilities': ['read_file'],
          },
      ]),
      throwsFormatException,
    );
    expect(db.links, hasLength(before));
    expect(db.tasks, isEmpty);
    expect(db.timeline.single['parts'], isNull);
  });
  test(
    'unknown export outcome survives restart and cannot be replayed',
    () async {
      final db = await AgentStore.open(paths);
      final project = await db.linkProject(
        '报告',
        (await root.createTemp()).path,
      );
      final id = await db.createTask(project, '导出');
      await db.start(db.tasks.single, 'run');
      await db.journalReport(id, 'run', 'result.md', saved: false);
      final restored = await AgentStore.open(paths);
      await expectLater(
        restored.journalReport(id, 'run', 'result.md', saved: false),
        throwsFormatException,
      );
      await restored.transition(
        id,
        WorkStatus.running,
        WorkStatus.interrupted,
        'run',
        report: '中断',
      );
      expect(restored.tasks.single.fields['result'], contains('写入未确认'));
    },
  );
  test(
    'isolated sessions, tasks, child, receipt and continuation survive reload',
    () async {
      final a = await AgentStore.open(paths);
      for (final name in ['a', 'b']) {
        final dir = await root.createTemp(name);
        final project = await a.linkProject('同名', dir.path);
        await a.createTask(project, name, constraints: '只读');
        expect(await dir.list().isEmpty, isTrue);
      }
      final t = a.tasks.first;
      final child = await a.child(t.id);
      final ids = await Future.wait(
        List.generate(
          5,
          (_) => a.append(
            'event',
            'system',
            '完成',
            projectId: t.projectId,
            taskId: t.id,
          ),
        ),
      );
      expect(ids.toSet(), hasLength(1));
      final next = await a.continueSession(t.sessionId, '保留约束');
      await expectLater(
        a.continueSession(t.sessionId, '过期'),
        throwsFormatException,
      );
      final b = await AgentStore.open(paths);
      expect(b.global, a.global);
      expect(b.projects.map((e) => e.id).toSet(), hasLength(2));
      expect(b.tasks.first.constraints, '只读');
      expect(b.tasks.first.status, WorkStatus.queued);
      expect(b.tasks.first.sessionId, next);
      expect(b.links.singleWhere((e) => e.id == child).parent, t.sessionId);
      expect((await b.read(child)).sandbox, t.root);
      expect(b.timeline.single['seq'], 1);
      final index = IndexRepository(paths);
      await index.rebuild();
      final sessions = SessionRepository(paths, index);
      expect(await sessions.list(), isEmpty);
      expect(await sessions.listArchived(), isEmpty);
      expect(
        await SyncRepository(
          paths: paths,
          indexRepository: index,
          sessionRepository: sessions,
          projectRepository: ProjectRepository(paths, index),
        ).manifest(),
        isEmpty,
      );
    },
  );
  test('reject wrong sandbox and preserve damaged state', () async {
    final a = await AgentStore.open(paths);
    final session = await a.read(a.global);
    session.sandbox = root.path;
    await expectLater(a.write(session), throwsFormatException);
    final state = File(a.statePath);
    await state.writeAsString('{"schemaVersion":2}');
    await expectLater(AgentStore.open(paths), throwsFormatException);
    expect(await state.readAsString(), '{"schemaVersion":2}');
  });
}
