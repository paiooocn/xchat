import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'sidebar_tab_test.dart' show buildState, pumpHome;

final class _Picked extends PlatformFile {
  _Picked(this.file);
  final String file;
  @override
  String get name => '参考.txt';
  @override
  Uri get uri => Uri.file(file);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Picker extends FilePickerPlatform {
  _Picker(this.file);
  final String file;
  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => [_Picked(file)];
}

void main() {
  testWidgets(
    'sidebar shows the conflicting task until resource lock releases',
    (tester) async {
      final app = (await tester.runAsync(buildState))!;
      await tester.runAsync(() => app.agent.ready);
      final manager = app.agent.manager!;
      final db = app.agent.store!;
      late Completer<void> release, entered;
      late Future<void> holder, waiter;
      await tester.runAsync(() async {
        // Like the filesystem Futures, both barriers belong to the real zone.
        release = Completer<void>();
        entered = Completer<void>();
        final p = await db.linkProject('资源项目', app.paths.projectsDir);
        final one = await db.createTask(p, '先写');
        final two = await db.createTask(p, '后读');
        await db.start(db.tasks.singleWhere((t) => t.id == one), 'first-run');
        await db.start(db.tasks.singleWhere((t) => t.id == two), 'second-run');
        holder = manager.resources.use(
          app.paths.projectsDir,
          () async {
            entered.complete();
            await release.future;
          },
          owner: one,
          write: true,
        );
        await entered.future.timeout(const Duration(seconds: 5));
        waiter = manager.resources.use(
          app.paths.projectsDir,
          () async {},
          owner: two,
        );
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (manager.resources.waitingFor(two) == null) {
          if (DateTime.now().isAfter(deadline)) {
            fail('waiting queue not reached');
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        final waitingTask = db.tasks.singleWhere((t) => t.id == two);
        expect(manager.visibleStatus(waitingTask).name, 'waitingResource');
        // Its durable ownership remains running for crash recovery.
        expect(waitingTask.status.name, 'running');
        expect(manager.resources.waitingFor(two)!.owners, [one]);
      });
      await pumpHome(tester, app);
      await tester.tap(find.text('会话').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('等待资源 · 占用或前序：资源项目 · 先写'), findsOneWidget);
      await tester.runAsync(() async {
        release.complete();
        await Future.wait([holder, waiter]).timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('等待资源 · 占用或前序'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 40)),
  );

  testWidgets(
    'project search filters sidebar; picker binds draft; note badge does not steal focus',
    (tester) async {
      final app = (await tester.runAsync(buildState))!;
      await pumpHome(tester, app);
      expect(app.initializedAgent, isNull);
      // Agent initialization performs real filesystem I/O. Start and await
      // it in the same real async zone, not from the widget test's fake clock.
      await tester.runAsync(
        () => app.agent.ready.timeout(const Duration(seconds: 10)),
      );
      await tester.tap(find.text('会话').last);
      await tester.pumpAndSettle();
      final db = app.agent.store!;
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('sidebar-delivery'),
      ))!;
      final project = (await tester.runAsync(
        () => db.linkProject('目标项目', dir.path),
      ))!;
      await tester.runAsync(
        () => db.linkProject('另一项目', app.paths.projectsDir),
      );
      final task = (await tester.runAsync(
        () => db.createTask(project, '目标任务'),
      ))!;
      app.agent.refresh();
      await tester.pumpAndSettle();
      final search = find.widgetWithText(TextField, '搜索项目、任务、工作记录');
      await tester.enterText(search, '目标任务');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, '目标任务'), findsOneWidget);
      expect(find.text('另一项目'), findsNothing);
      await tester.tap(find.byTooltip('清除智能体搜索'));
      await tester.pumpAndSettle();
      expect(find.text('另一项目'), findsOneWidget);
      await tester.tap(find.byTooltip('选中项目：目标项目'));
      await tester.pumpAndSettle();
      final old = FilePickerPlatform.instance;
      addTearDown(() => FilePickerPlatform.instance = old);
      FilePickerPlatform.instance = _Picker('${dir.path}/参考.txt');
      await tester.tap(find.byTooltip('添加任务附件'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(InputChip, '参考.txt'), findsOneWidget);
      await tester.tap(find.byTooltip('选中项目：另一项目'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(InputChip, '参考.txt'), findsNothing);
      await tester.tap(find.text('笔记').last);
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => db.append(
          'task:run:completed',
          'system',
          '完成回报',
          projectId: project,
          taskId: task,
        ),
      );
      app.agent.refresh();
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '1 条未读智能体汇报',
        ),
        findsOneWidget,
      );
      expect(find.text('完成回报'), findsNothing);
      await tester.tap(find.text('智能体').last);
      await tester.pumpAndSettle();
      // The widget initiates the seen-marker write in the fake frame zone.
      // Alternate both queues, since real I/O completion alone cannot advance
      // its fake-async continuations.
      for (var i = 0; i < 150 && db.unreadTaskReports > 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('完成回报', findRichText: true), findsWidgets);
      expect(db.unreadTaskReports, 0);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() => dir.delete(recursive: true));
    },
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
