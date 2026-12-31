import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/task_manager.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'one project awaits approval while another replans once and conversation stays available',
    () async {
      final app = await buildState();
      final db = await AgentStore.open(app.paths);
      final dev = await db.linkProject('开发', app.paths.sessionsDir);
      final finance = await db.linkProject('财务', app.paths.projectsDir);
      final release = Completer<void>();
      final seen = <String>[];
      Future<void> until(bool Function() test) async {
        for (var i = 0; i < 500 && !test(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(test(), isTrue);
      }

      final manager = TaskManager(
        app,
        db,
        () {},
        worker: (task) async {
          seen.add(task.constraints);
          if (task.projectId == dev) {
            final run = task.fields['runId'] as String;
            await db.transition(
              task.id,
              WorkStatus.running,
              WorkStatus.waitingApproval,
              run,
            );
            await app.approvalCenter.request(
              sessionId: task.sessionId,
              sessionTitle: '开发',
              tool: 'inventory_root',
              arguments: '{}',
              scope: (
                projectId: dev,
                workTaskId: task.id,
                root: task.root,
                runId: run,
              ),
            );
            await db.transition(
              task.id,
              WorkStatus.waitingApproval,
              WorkStatus.running,
              run,
            );
          } else if (!task.constraints.contains('退款单列')) {
            await release.future;
          }
          return task.constraints;
        },
      );
      for (final p in [dev, finance]) {
        final id = await db.append(
          p,
          'user',
          p == dev ? '检查刷新' : '统计开支',
          projectId: p,
        );
        await manager.create(db.timeline.singleWhere((e) => e['id'] == id));
      }
      await until(() => app.approvalCenter.hasPending && seen.length == 2);
      final task = db.tasks.last;
      for (var i = 0; i < 2; i++) {
        await db.append(
          'supplement',
          'user',
          '退款单列',
          projectId: finance,
          taskId: task.id,
        );
      }
      await db.append('query', 'user', '现在进度如何');
      release.complete();
      await until(() => db.tasks.last.status == WorkStatus.waitingInput);
      expect(seen.where((s) => s.contains('退款单列')), hasLength(1));
      expect(db.tasks.first.status, WorkStatus.waitingApproval);
      expect(db.tasks.first.constraints, '检查刷新');
      expect(db.timeline.where((e) => e['author'] == 'system'), hasLength(1));
      final req = app.approvalCenter.pending.single;
      expect(req.scope!.projectId, dev);
      app.approvalCenter.resolve(req.id, true);
      await until(() => db.tasks.first.status == WorkStatus.waitingInput);
      expect(db.timeline.where((e) => e['author'] == 'system'), hasLength(2));
      manager.dispose();
      app.dispose();
    },
  );
}
