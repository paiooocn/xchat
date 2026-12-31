import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/data/agent_store.dart';
import 'project_archive_cascade_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'ordinary project recycle preserves nested linked files via alias',
    () async {
      final app = await buildState();
      final ordinary = await app.createProject(name: '历史项目');
      final child = await Directory(ordinary.sandbox).createTemp();
      final file = await File('${child.path}/data').writeAsString('keep');
      final link = await Link('${app.paths.root}/alias').create(child.path);
      final db = await AgentStore.open(app.paths);
      final id = await db.linkProject('关联', link.path);
      await app.deleteProject(ordinary.id);
      expect(await file.readAsString(), 'keep');
      expect(await child.list().length, 1);
      await db.changeDirectory(id, child.path);
      expect(db.projects.single.version, 2);
      await db.changeDirectory(id, null);
      expect(await file.readAsString(), 'keep');
      expect(await child.list().length, 1);
    },
    skip: Platform.isWindows,
  );
  test(
    'lost grant and missing directory fail closed for work and child',
    () async {
      final app = await buildState();
      final dir = await Directory(app.paths.root).createTemp();
      final db = await AgentStore.open(app.paths);
      final project = await db.linkProject('目录', dir.path);
      final task = await db.createTask(project, '检查');
      final child = await db.child(task);
      final work = await db.read(db.tasks.single.sessionId);
      await db.validateSandbox(work);
      await expectLater(db.changeDirectory(project, null), throwsStateError);
      await dir.delete();
      await expectLater(db.validateSandbox(work), throwsFormatException);
      await expectLater(
        db.validateSandbox(await db.read(child)),
        throwsFormatException,
      );
      expect(await dir.exists(), isFalse);
    },
  );
}
