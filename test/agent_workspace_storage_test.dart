import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/core/shared_folder.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/pages/agent_panel.dart';

import 'sidebar_tab_test.dart' show buildState;

Future<void> copyTree(Directory src, Directory dst) async {
  await dst.create(recursive: true);
  await for (final child in src.list(followLinks: false)) {
    final dest = p.join(dst.path, p.basename(child.path));
    if (child is Directory) await copyTree(child, Directory(dest));
    if (child is File) await child.copy(dest);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late AppPaths paths;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('xchat-relocation-');
    paths = await AppPaths.init(overrideRoot: p.join(temp.path, 'original'));
  });
  tearDown(() => temp.delete(recursive: true));

  test(
    'copied roots move only owned work, scratch and owned attachments; links require confirmation',
    () async {
      final old = await AgentStore.open(paths);
      final managed = await old.createManagedProject('同名项目');
      final managedRoot = old.projects.single.root;
      final external = await Directory(
        p.join(paths.root, 'user-chosen'),
      ).create();
      // Even a linked directory underneath the old data root is not app-owned.
      final externalFile = await File(
        p.join(external.path, 'evidence.txt'),
      ).writeAsString('unchanged');
      final linked = await old.linkProject('同名项目', external.path);
      final wid = await old.createTask(managed, '托管');
      final lid = await old.createTask(linked, '关联');
      final work = old.tasks.singleWhere((x) => x.id == wid);
      final sid = work.sessionId;
      final child = await old.child(wid);
      await File(p.join(managedRoot, 'output.txt')).writeAsString('result');
      final session = await old.read(sid);
      session.messages.add(
        SessionMessage(role: MessageRole.user, content: '保留 $managedRoot'),
      );
      await old.write(session);
      // Legacy absolute file/image references in otherwise valid XML.
      final xmlPath = p.join(paths.agentsDir, old.id, 'sessions', '$sid.xml');
      final xml = File(xmlPath);
      await xml.writeAsString(
        (await xml.readAsString()).replaceFirst(
          '<user>',
          '<user><files><file>$managedRoot/output.txt</file><file>${externalFile.path}</file></files>',
        ),
      );
      final copied = Directory(p.join(temp.path, 'restored'));
      await copyTree(Directory(paths.root), copied);
      final dest = await AppPaths.init(overrideRoot: copied.path);
      final db = await AgentStore.open(dest);
      final own = db.projects.singleWhere((x) => x.id == managed);
      expect(own.root, p.join(copied.path, 'workspaces', db.id, managed));
      expect(
        await File(p.join(own.root, 'output.txt')).readAsString(),
        'result',
      );
      expect((await db.read(child)).sandbox, own.root);
      await db.validateSandbox(await db.read(child));
      // Legacy historical attachment paths remain readable in execution
      // records but must not become an upload authorization after migration.
      await expectLater(
        db.validateSandbox(await db.read(sid)),
        throwsFormatException,
      );
      await db.validateSandbox(await db.read(db.global));
      final migrated = (await db.read(sid)).messages.last;
      expect(migrated.content, '保留 $managedRoot');
      expect(migrated.attachments.map((a) => a.path), [
        p.join(own.root, 'output.txt'),
        externalFile.path,
      ]);
      final previous = db.tasks.singleWhere((t) => t.id == lid);
      expect(previous.root, external.path);
      expect(previous.status, WorkStatus.interrupted);
      expect(
        db.projects.singleWhere((x) => x.id == linked).needsReauthorization,
        isTrue,
      );
      await expectLater(
        db.validateSandbox(await db.read(previous.sessionId)),
        throwsFormatException,
      );
      await expectLater(
        db.createTask(linked, 'no silent access'),
        throwsStateError,
      );
      await db.changeDirectory(linked, external.path);
      await db.validateSandbox(await db.read(previous.sessionId));
      expect(
        db.tasks.singleWhere((x) => x.id == lid).status,
        WorkStatus.interrupted,
      );
      final again = await AgentStore.open(dest);
      expect(
        again.projects.singleWhere((x) => x.id == linked).needsReauthorization,
        isFalse,
      );
      expect(again.links.map((x) => x.id), db.links.map((x) => x.id));
      expect(await xml.readAsString(), contains(managedRoot));
      expect(await externalFile.readAsString(), 'unchanged');
      expect(shareGroups.containsKey('workspaces'), isFalse);
      expect(shareGroups.containsKey('agents'), isFalse);
    },
  );

  test(
    'staged root selection leaves all live writes at their original root',
    () async {
      final db = await AgentStore.open(paths);
      final next = p.join(temp.path, 'next');
      await AppPaths.setRoot(next);
      expect(AppPaths.instance.root, paths.root);
      await db.append('old', 'system', '在途写入');
      expect(await Directory(p.join(next, 'agents')).exists(), isFalse);
      final restarted = await AppPaths.init();
      expect(restarted.root, next);
      expect((await AgentStore.open(restarted)).timeline, isEmpty);
      expect((await AgentStore.open(paths)).timeline.single['text'], '在途写入');
    },
  );

  test(
    'damaged work record preserves bytes and does not block healthy work',
    () async {
      final first = await AgentStore.open(paths);
      final pid = await first.createManagedProject('repair');
      final tid = await first.createTask(pid, 'bad');
      final sid = first.tasks.single.sessionId;
      final healthy = await first.createTask(pid, 'healthy');
      final file = File(
        p.join(paths.agentsDir, first.id, 'sessions', '$sid.xml'),
      );
      await file.writeAsString('<broken');
      final reopened = await AgentStore.open(paths);
      expect(reopened.damagedSessions, {sid});
      expect(
        reopened.tasks.singleWhere((t) => t.id == tid).status,
        WorkStatus.interrupted,
      );
      expect(
        reopened.tasks.singleWhere((t) => t.id == healthy).status,
        WorkStatus.queued,
      );
      expect(await file.readAsString(), '<broken');
      expect((await reopened.read(reopened.global)).id, first.global);
    },
  );

  test(
    'corrupt active coordinator remains inspectable and is not retried',
    () async {
      final first = await AgentStore.open(paths);
      final entry = await first.append('message', 'user', '不能自动重放');
      final sid = first.global;
      final file = File(
        p.join(paths.agentsDir, first.id, 'sessions', '$sid.xml'),
      );
      await file.writeAsString('corrupt');
      final reopened = await AgentStore.open(paths);
      expect(reopened.global, isNot(sid));
      expect(
        reopened.links.singleWhere((x) => x.id == reopened.global).previous,
        sid,
      );
      expect(reopened.messageById(entry)!['delivery'], 'running');
      expect(await file.readAsString(), 'corrupt');
    },
  );

  test(
    'managed directory retains files on unlink and rejects forged ownership',
    () async {
      final db = await AgentStore.open(paths);
      final pid = await db.createManagedProject('报告');
      final root = db.projects.single.root;
      await File('$root/result.txt').writeAsString('保留');
      await db.createTask(pid, '核对');
      final session = await db.read(db.tasks.single.sessionId);
      await db.validateSandbox(session);
      await File('$root/.xchat-owner').writeAsString('不是该项目');
      await expectLater(db.validateSandbox(session), throwsFormatException);
      await db.transition(
        db.tasks.single.id,
        WorkStatus.queued,
        WorkStatus.cancelled,
        'stop',
      );
      await db.changeDirectory(pid, null);
      expect(await File('$root/result.txt').readAsString(), '保留');
      expect(db.projects.single.linked, isFalse);
    },
  );

  test(
    'archive validates ownership, activities, shared aliases and version; preserves files',
    () async {
      final db = await AgentStore.open(paths);
      final id = await db.createManagedProject('待归档');
      final project = db.projects.single;
      final data = await File('${project.root}/output.txt').writeAsString('成果');
      await db.createTask(id, '活动任务');
      await expectLater(
        db.archiveManaged(id, expectedVersion: project.version),
        throwsStateError,
      );
      await db.transition(
        db.tasks.single.id,
        WorkStatus.queued,
        WorkStatus.cancelled,
        'stop',
      );
      final nested = await Directory('${project.root}/nested').create();
      final alias = await db.linkProject('共享引用', nested.path);
      await expectLater(
        db.archiveManaged(id, expectedVersion: project.version),
        throwsStateError,
      );
      await db.changeDirectory(alias, null);
      await expectLater(
        db.archiveManaged(
          id,
          expectedVersion: project.version,
          otherRoots: [paths.root],
        ),
        throwsStateError,
      );
      final marker = File('${project.root}/.xchat-owner');
      final own = await marker.readAsString();
      await marker.writeAsString('fake');
      await expectLater(
        db.archiveManaged(id, expectedVersion: project.version),
        throwsFormatException,
      );
      await marker.writeAsString(own);
      await db.archiveManaged(id, expectedVersion: project.version);
      final archived = db.projects.singleWhere((p) => p.id == id);
      expect(archived.linked, isFalse);
      expect(archived.fields['archivedAt'], isNotNull);
      expect(await data.readAsString(), '成果');
      bool recycled = false;
      await AgentStore.recycleIfUnlinked(paths, project.root, () async {
        recycled = true;
      });
      expect(recycled, isFalse);
      await expectLater(
        db.archiveManaged(id, expectedVersion: project.version, restore: true),
        throwsFormatException,
      );
      await db.archiveManaged(
        id,
        expectedVersion: archived.version,
        restore: true,
      );
      expect(db.projects.singleWhere((p) => p.id == id).linked, isTrue);
      expect(await data.readAsString(), '成果');
    },
  );

  test(
    'legacy manifest discovers coordinator scratch root and converges',
    () async {
      final source = await AgentStore.open(paths);
      final state = File(source.statePath);
      final json = jsonDecode(await state.readAsString()) as Map;
      json.remove('storageRoot');
      json.remove('installation');
      await state.writeAsString(jsonEncode(json));
      final dst = Directory(p.join(temp.path, 'legacy'));
      await copyTree(Directory(paths.root), dst);
      final reopened = await AgentStore.open(
        await AppPaths.init(overrideRoot: dst.path),
      );
      expect(reopened.global, source.global);
      expect(
        (await reopened.read(reopened.global)).sandbox,
        startsWith(dst.path),
      );
    },
  );

  testWidgets(
    'sidebar creates and selects a managed project without a file picker',
    (tester) async {
      final app = (await tester.runAsync(buildState))!;
      await tester.runAsync(() => app.agent.ready);
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: app,
          child: const MaterialApp(
            home: Scaffold(body: AgentPanel(sidebar: true)),
          ),
        ),
      );
      // Create the dialog future in the real I/O zone as well as resolving it.
      await tester.runAsync(() => tester.tap(find.byTooltip('新建托管项目')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '编辑部',
      );
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(FilledButton, '创建'));
        for (int i = 0; i < 500 && app.agent.project == null; ++i) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpAndSettle();
      expect(app.agent.project?.name, '编辑部');
      expect(app.agent.project?.managed, isTrue);
      expect(find.byTooltip('取消选中项目：编辑部'), findsOneWidget);
    },
  );
}
