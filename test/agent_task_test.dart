import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/task_manager.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'scope, nonblocking receipt, idempotent creation and result attribution',
    () async {
      final app = await buildState();
      final db = await AgentStore.open(app.paths);
      final project = await db.linkProject('测试', app.paths.sessionsDir);
      await db.append('input', 'user', '清点顶层目录', projectId: project);
      final request = db.timeline.single;
      final gate = Completer<String>();
      var calls = 0;
      final manager = TaskManager(
        app,
        db,
        () {},
        worker: (task) async {
          calls++;
          return gate.future;
        },
      );
      expect(
        manager.tools({'id': 'none'}).map((t) => t.name),
        isNot(contains('create_task')),
      );
      expect(
        manager.tools(request).map((t) => t.name),
        contains('create_task'),
      );
      final id = await manager.create(request);
      expect(await manager.create(request), id);
      await db.append('other', 'user', '现在情况如何');
      gate.complete('待核对');
      while (db.tasks.single.status != WorkStatus.waitingInput) {
        if (manager.error != null) fail(manager.error!);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(calls, 1);
      expect(db.timeline.last['workTaskId'], id);
      expect(db.timeline.last['text'], contains('待核对'));
      expect(
        (await AgentStore.open(app.paths)).tasks.single.fields['result'],
        '待核对',
      );
      manager.dispose();
    },
  );

  test(
    'bounded dispatch, pause and cancel suppress late worker results',
    () async {
      final app = await buildState();
      final db = await AgentStore.open(app.paths);
      final project = await db.linkProject('目录', app.paths.sessionsDir);
      final gates = <String, Completer<String>>{};
      final manager = TaskManager(
        app,
        db,
        () {},
        worker: (task) {
          final gate = Completer<String>();
          gates[task.id] = gate;
          return gate.future;
        },
      );
      Future<void> until(bool Function() ready) async {
        while (!ready()) {
          if (manager.error != null) fail(manager.error!);
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      for (var i = 0; i < 3; i++) {
        await db.append('m$i', 'user', '清点', projectId: project);
        await manager.create(db.timeline.last);
      }
      await until(() => gates.length == 2);
      expect(db.tasks.last.status, WorkStatus.queued);
      final first = db.tasks.first;
      await manager.control(first, WorkStatus.paused);
      gates[first.id]!.complete('过期');
      await until(() => gates.length == 3);
      expect(db.tasks.first.status, WorkStatus.paused);
      final old = gates[first.id];
      await manager.control(db.tasks.first, WorkStatus.queued);
      gates[db.tasks.last.id]!.complete('ok');
      await until(() => gates[first.id] != old);
      expect(db.tasks.first.sessionId, isNot(first.sessionId));
      await expectLater(
        db.transition(
          first.id,
          WorkStatus.running,
          WorkStatus.completed,
          first.fields['runId'] as String,
        ),
        throwsFormatException,
      );
      await manager.control(db.tasks.first, WorkStatus.cancelled);
      gates[first.id]!.complete('迟到');
      gates[db.tasks.elementAt(1).id]!.complete('ok');
      await until(() => db.tasks.every((t) => t.status != WorkStatus.running));
      expect(db.tasks.first.status, WorkStatus.cancelled);
      expect(db.tasks.first.fields['result'], '已取消');
      manager.dispose();
    },
  );

  test('queued request cannot follow a rebound project', () async {
    final app = await buildState();
    final db = await AgentStore.open(app.paths);
    final project = await db.linkProject('项目', app.paths.sessionsDir);
    await db.append('queued', 'user', '清点目录', projectId: project);
    await db.changeDirectory(project, app.paths.projectsDir);
    final manager = TaskManager(app, db, () {});
    await expectLater(manager.create(db.timeline.single), throwsStateError);
    expect(db.tasks, isEmpty);
    manager.dispose();
  });
}
