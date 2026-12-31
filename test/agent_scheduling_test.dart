import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/resources.dart';
import 'package:xchat/agent/workspace/task_manager.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'late instructions prevent stale report, survive reload and stay scoped',
    () async {
      final app = await buildState();
      final db = await AgentStore.open(app.paths);
      final p = await db.linkProject('项目', app.paths.sessionsDir);
      for (final key in ['a', 'b']) {
        await db.createTask(
          p,
          '同名',
          requestId: key,
          commandId: '$key:inventory',
        );
      }
      final first = db.tasks.first;
      await db.start(first, 'run1');
      for (var i = 0; i < 2; i++) {
        await db.append('one', 'user', '退款单列', projectId: p, taskId: first.id);
      }
      await db.transition(
        first.id,
        WorkStatus.running,
        WorkStatus.completed,
        'run1',
        report: '旧结果',
      );
      final second = await AgentStore.open(app.paths);
      expect(second.tasks.first.status, WorkStatus.queued);
      expect(second.timeline.single['text'], '退款单列');
      final next = await second.start(second.tasks.first, 'run2');
      expect(next!.constraints.split('退款单列'), hasLength(2));
      expect(second.pendingFor(first.id), isEmpty);
      expect(second.tasks.last.constraints, isEmpty);
      final manager = TaskManager(app, second, () {});
      await manager.control(second.tasks.last, WorkStatus.cancelled);
      await second.transition(
        first.id,
        WorkStatus.running,
        WorkStatus.waitingApproval,
        'run2',
      );
      await manager.recover();
      expect(second.tasks.first.status, WorkStatus.interrupted);
      expect(second.tasks.last.status, WorkStatus.cancelled);
      expect(second.timeline.first['taskDelivery'], 'interrupted');
      manager.dispose();
    },
  );
  test(
    'nested exclusive operations serialize and recheck external edits',
    () async {
      final resources = WorkspaceResources();
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final nested = await dir.createTemp();
      final sibling = await dir.createTemp();
      final entered = Completer<void>(), release = Completer<void>();
      final held = resources.use(nested.path, () async {
        entered.complete();
        await release.future;
      }, write: true);
      await entered.future;
      var changed = false;
      final waiting = resources.use(
        dir.path,
        () async => fail('stale operation ran'),
        write: true,
        unchanged: () async => !changed,
      );
      final check = expectLater(waiting, throwsStateError);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      changed = true;
      release.complete();
      await Future.wait([held, check]);
      expect(await resources.use(sibling.path, () async => 1), 1);
    },
  );

  test(
    'resource owner, FIFO wait and cancellation remain visible and safe',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final nested = await dir.createTemp();
      var changes = 0;
      final resource = WorkspaceResources(onChanged: () => changes++);
      final active = Completer<void>(), release = Completer<void>();
      final held = resource.use(dir.path, () async {
        active.complete();
        await release.future;
      }, owner: 'holder'); // Read holder.
      await active.future;
      final write = resource.use(
        nested.path,
        () async => fail('cancelled write ran'),
        owner: 'writer',
        write: true,
      );
      final rejected = expectLater(write, throwsStateError);
      Future<void> until(bool Function() done) async {
        final deadline = DateTime.now().add(const Duration(seconds: 4));
        while (!done()) {
          if (DateTime.now().isAfter(deadline)) fail('resource wait timeout');
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }

      await until(() => resource.waitingFor('writer') != null);
      expect(resource.waitingFor('writer')!.owners, ['holder']);
      final reader = resource.use(nested.path, () async => 7, owner: 'reader');
      await until(() => resource.waitingFor('reader') != null);
      // The current read holder and reader can share, but earlier queued
      // overlapping write must be respected.
      expect(resource.waitingFor('reader')!.owners, ['writer']);
      resource.cancelWaiters('writer');
      await rejected;
      expect(resource.waitingFor('writer'), isNull);
      expect(await reader, 7);
      release.complete();
      await held;
      expect(resource.waitingFor('reader'), isNull);
      expect(changes, greaterThanOrEqualTo(4));
    },
  );

  test('persisted cancellation overrides late success exactly once', () async {
    final app = await buildState();
    final db = await AgentStore.open(app.paths);
    final p = await db.linkProject('项目', app.paths.sessionsDir);
    final id = await db.createTask(p, '清点');
    await db.start(db.tasks.single, 'batch');
    expect(await db.requestStop(db.tasks.single, WorkStatus.cancelled), isTrue);
    final restored = await AgentStore.open(app.paths);
    await restored.transition(
      id,
      WorkStatus.running,
      WorkStatus.completed,
      'batch',
      report: '过期成功',
    );
    expect(restored.tasks.single.status, WorkStatus.cancelled);
    expect(restored.timeline.single['text'], isNot(contains('过期成功')));
    await expectLater(
      restored.transition(
        id,
        WorkStatus.running,
        WorkStatus.completed,
        'batch',
        report: '重复',
      ),
      throwsFormatException,
    );
    expect(restored.timeline.length, 1);
  });
}
