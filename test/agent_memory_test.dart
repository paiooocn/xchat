import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/data/agent_store.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'local memory can be corrected and cleared, scope survives restart',
    () async {
      final app = await buildState();
      final db = await AgentStore.open(app.paths);
      final dir = await Directory(app.paths.root).createTemp();
      final p = await db.linkProject('甲', dir.path);
      final q = await db.linkProject('乙', app.paths.sessionsDir);
      final t = await db.createTask(p, '任务');
      await db.createTask(q, '任务');
      await db.saveMemory('全局偏好');
      await db.saveMemory('旧约定', projectId: p, version: 1);
      await db.saveMemory('仅甲', projectId: p, version: 1);
      await db.saveMemory('任务证据', projectId: p, taskId: t, version: 1);
      final reloaded = await AgentStore.open(app.paths);
      expect(reloaded.memoryNote(), isNot(contains('仅甲')));
      expect(reloaded.memoryNote(reloaded.tasks.first), contains('任务证据'));
      expect(reloaded.memoryNote(reloaded.tasks.last), isNot(contains('任务证据')));
      expect(reloaded.memoryNote(reloaded.tasks.last), contains('全局偏好'));
      expect(reloaded.memoryNote(reloaded.tasks.first), isNot(contains('旧约定')));
      await reloaded.saveMemory('', projectId: p, version: 1);
      expect(reloaded.memory(projectId: p), isEmpty);
      await expectLater(
        reloaded.saveMemory('错误', projectId: q, taskId: t, version: 1),
        throwsStateError,
      );
      expect(await dir.list().isEmpty, isTrue);
    },
  );
}
