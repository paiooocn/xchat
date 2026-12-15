import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/config_repository.dart';
import 'package:xchat/data/index_repository.dart';
import 'package:xchat/data/project_repository.dart';
import 'package:xchat/data/session_repository.dart';
import 'package:xchat/data/template_repository.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/pages/home_page.dart';
import 'package:xchat/ui/widgets/file_preview_stage.dart';
import 'package:xchat/ui/widgets/session_files_view.dart';

import 'helpers/test_theme.dart';

/// 造一个带工作目录产出文件的 AppState。
///
/// 真实磁盘 I/O —— 只能在 [tester.runAsync] 里调用（GOTCHAS §19）。
Future<AppState> buildState({
  List<String> files = const <String>['shot.png', 'img2.jpg', 'report.md', 'plot.py'],
  Map<String, String> contents = const <String, String>{},
  List<String> extra = const <String>[],
  bool createSandbox = true,
  bool showCodeFiles = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  final tmp = Directory.systemTemp.createTempSync('xchat_files');
  final paths = await AppPaths.init(overrideRoot: tmp.path);
  final index = IndexRepository(paths);
  final state = AppState(
    paths: paths,
    configRepository: ConfigRepository(paths),
    sessionRepository: SessionRepository(paths, index),
    templateRepository: TemplateRepository(paths),
    projectRepository: ProjectRepository(paths, index),
    indexRepository: index,
  );
  await state.load();
  final project = await state.createProject(name: 'P1', showCodeFiles: showCodeFiles);
  final session = await state.createSession(projectId: project.id);
  if (createSandbox) {
    final sandbox = Directory(session.sandbox)..createSync(recursive: true);
    for (final name in <String>[...files, ...extra]) {
      final file = File('${sandbox.path}/$name');
      file.parent.createSync(recursive: true);
      // 扩展名决定分类；正文可覆盖（md / 文本预览用真内容）。
      file.writeAsStringSync(contents[name] ?? '0123456789');
    }
  } else {
    // 建项目会顺手写 .memory/ 骨架——把整个工作目录删掉，才能测「无目录」。
    try {
      Directory(session.sandbox).deleteSync(recursive: true);
    } on FileSystemException {
      // 本来就不存在。
    }
  }
  await state.persistSession(session);
  await state.refreshSessions();
  return state;
}

Future<void> pumpHome(WidgetTester tester, AppState state) async {
  await tester.pumpWidget(
    ChangeNotifierProvider<AppState>.value(
      value: state,
      child: MaterialApp(theme: testTheme(), home: const HomePage()),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

/// 让「假时钟推进 + 真实事件循环转一下」交替进行，直到 [finder] 命中。
///
/// 资源视图的扫描是真实 I/O，只用 pumpAndSettle 会停在骨架屏（GOTCHAS §14）。
Future<void> pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 20));
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  fail('等待超时：$finder');
}

/// 打开当前会话的对话面板（照 `home_flow_test` 的侧栏点击路径）。
Future<void> openChat(WidgetTester tester) async {
  await tester.tap(find.text('P1').first);
  await tester.pumpAndSettle();
  await tester.tap(find.text('(未命名会话)').first);
  await pumpUntilFound(tester, find.byType(SessionChatPanel));
  await tester.pumpAndSettle();
}

/// 资源卡片数量（按 key 前缀数，用来验证「计数 = 条目」恒等）。
int cardCount(WidgetTester tester) => tester
    .widgetList<GestureDetector>(find.byType(GestureDetector))
    .where((w) =>
        w.key is ValueKey<String> &&
        (w.key as ValueKey<String>).value.startsWith('files-card-'))
    .length;

void main() {
  testWidgets('顶栏「资源 n」胶囊常驻并显示缓存计数', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    await pumpHome(tester, state);
    await openChat(tester);

    final pill = find.byKey(const Key('chat-files-toggle'));
    expect(pill, findsOneWidget);
    expect(find.text('资源'), findsOneWidget);
    // 计数来自后台扫描的缓存（不是 build 里扫盘）。
    // 「代码」类文件默认不看（项目配置），所以 4 个文件里只算 3 个。
    await pumpUntilFound(tester, find.text('3'));
    expect(
      find.descendant(of: pill, matching: find.text('3')),
      findsOneWidget,
    );
  });

  testWidgets('n=0 时胶囊不带数字', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(
      () async => state = await buildState(files: <String>[]),
    );
    await pumpHome(tester, state);
    await openChat(tester);

    final pill = find.byKey(const Key('chat-files-toggle'));
    await pumpUntilFound(tester, find.text('资源'));
    expect(pill, findsOneWidget);
    expect(
      find.descendant(of: pill, matching: find.text('0')),
      findsNothing,
    );
  });

  testWidgets('点胶囊进资源视图，返回条回对话', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    await pumpHome(tester, state);
    await openChat(tester);

    await tester.tap(find.byKey(const Key('chat-files-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('chat-view-back')), findsOneWidget);
    // 三栏：左导航 + 中浏览 + 右预览。
    await pumpUntilFound(tester, find.byKey(const Key('files-nav')));
    expect(find.byKey(const Key('files-toolbar')), findsOneWidget);
    expect(find.byKey(const Key('files-preview')), findsOneWidget);
    // 底部输入区仍在（引用到对话不用切视图）。
    expect(find.byType(SessionChatPanel), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat-view-back')));
    await tester.pump();
    expect(find.byKey(const Key('chat-view-back')), findsNothing);
    expect(find.byKey(const Key('files-nav')), findsNothing);
    expect(find.byKey(const Key('chat-files-toggle')), findsOneWidget);
  });

  testWidgets('类型筛选生效，且导航计数 = 条目数', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    await pumpHome(tester, state);
    await openChat(tester);
    await tester.tap(find.byKey(const Key('chat-files-toggle')));
    await pumpUntilFound(tester, find.byKey(const Key('files-card-shot.png')));

    // 全部 = 3 项（plot.py 属于「代码」，默认不看）。
    final allRow = find.byKey(const Key('files-nav-all'));
    expect(find.descendant(of: allRow, matching: find.text('3')), findsOneWidget);
    expect(cardCount(tester), 3);

    await tester.tap(find.byKey(const Key('files-nav-image')));
    await tester.pump();
    await pumpUntilFound(tester, find.text('2'));

    final imageRow = find.byKey(const Key('files-nav-image'));
    expect(find.descendant(of: imageRow, matching: find.text('2')), findsOneWidget);
    // 非图片卡片被收起来（分组不列空组，且条目只剩图片）。
    expect(find.byKey(const Key('files-card-report.md')), findsNothing);
    expect(cardCount(tester), 2, reason: '左导航计数必须与条目恒等');
    expect(find.byKey(const Key('files-card-shot.png')), findsOneWidget);
    expect(find.byKey(const Key('files-card-img2.jpg')), findsOneWidget);
    expect(find.byKey(const Key('files-card-report.md')), findsNothing);

    // 再点同一个类型 = 回到全部。
    await tester.tap(imageRow);
    await tester.pump();
    expect(cardCount(tester), 3);
  });

  testWidgets('网格 ⇄ 列表切换', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    await pumpHome(tester, state);
    await openChat(tester);
    await tester.tap(find.byKey(const Key('chat-files-toggle')));
    await pumpUntilFound(tester, find.byKey(const Key('files-card-shot.png')));

    expect(find.byKey(const Key('files-grid')), findsWidgets);
    expect(find.byKey(const Key('files-list-header')), findsNothing);

    await tester.tap(find.byKey(const Key('files-mode-list-label')));
    await tester.pump();
    await pumpUntilFound(tester, find.byKey(const Key('files-list-header')));
    expect(find.text('修改时间'), findsWidgets);
    // 表头可点排序：点「名称」切到按名称排（每个分组一套表头，取第一列）。
    await tester.tap(find.text('名称').first);
    await tester.pump();
    expect(find.byKey(const Key('files-row-img2.jpg')), findsOneWidget);

    await tester.tap(find.byKey(const Key('files-mode-grid-label')));
    await tester.pump();
    await pumpUntilFound(tester, find.byKey(const Key('files-card-shot.png')));
    expect(find.byKey(const Key('files-list-header')), findsNothing);
  });

  testWidgets('点条目 → 右栏出现元数据', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    await pumpHome(tester, state);
    await openChat(tester);
    await tester.tap(find.byKey(const Key('chat-files-toggle')));
    await pumpUntilFound(tester, find.byKey(const Key('files-card-report.md')));

    // 未选中 → 提示语（先确认预览栏存在）。
    expect(find.byKey(const Key('files-preview')), findsOneWidget);

    await tester.tap(find.byKey(const Key('files-card-report.md')));
    // 卡片同时绑了 onTap / onDoubleTap：单击要等双抢超时（300ms）才派发给 onTap。
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('元数据'), findsOneWidget);
    expect(find.text('相对路径'), findsOneWidget);
    expect(find.text('report.md'), findsWidgets);
    // 动作条只有 4 个（P5：一期只读，无删除/重命名）。
    for (final key in <String>['preview', 'stage', 'copy', 'open']) {
      expect(
        find.byKey(Key('files-action-$key')),
        findsOneWidget,
        reason: 'files-action-$key',
      );
    }
    expect(find.text('删除'), findsNothing);
    expect(find.text('重命名'), findsNothing);
  });

  testWidgets('预览栏收起成 40px 竖轨并持久化', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    await pumpHome(tester, state);
    await openChat(tester);
    await tester.tap(find.byKey(const Key('chat-files-toggle')));
    await pumpUntilFound(tester, find.byKey(const Key('files-card-report.md')));

    // 先选中一项，预览栏才有头部与收起按钮。
    await tester.tap(find.byKey(const Key('files-card-report.md')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('files-preview-collapse')), findsOneWidget);

    await tester.tap(find.byKey(const Key('files-preview-collapse')));
    await tester.pump();
    expect(find.byKey(const Key('files-preview-rail')), findsOneWidget);
    expect(find.byKey(const Key('files-preview')), findsNothing);
    expect(
      tester.getSize(find.byKey(const Key('files-preview-rail'))).width,
      kFilesRailWidth,
    );
    // 给 prefs 写入留出真实事件循环的时间（不能只用假时钟）。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    await tester.tap(find.byKey(const Key('files-preview-expand')));
    await tester.pump();
    expect(find.byKey(const Key('files-preview')), findsOneWidget);
  });

  testWidgets('断点：预览栏 / 左导航按宽度降级', (tester) async {
    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    final session = state.sessions.first;
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          theme: testTheme(),
          home: Scaffold(
            // 资源视图可用宽 950（< kFilesPreviewMinWidth）。
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 950,
                height: 700,
                child: SessionFilesView(
                  sandbox: session.sandbox,
                  onBack: () {},
                  onStage: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await pumpUntilFound(tester, find.byKey(const Key('files-card-shot.png')));

    expect(find.byKey(const Key('files-preview')), findsNothing);
    expect(find.byKey(const Key('files-nav')), findsNothing);
    expect(find.byKey(const Key('files-type-chips')), findsOneWidget);
  });

  testWidgets('类别 chips 放不下时：滚轮横向滚、拖动也能滚', (tester) async {
    late AppState state;
    await tester.runAsync(
      () async => state = await buildState(
        extra: const <String>[
          'video.mp4',
          'voice.mp3',
          'sales.csv',
          'deck.pptx',
        ],
      ),
    );
    final session = state.sessions.first;
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          theme: testTheme(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                // 边栏宽度量级（< kFilesNavMinWidth ⇒ 顶部 chips 行）。
                width: 340,
                height: 600,
                child: SessionFilesView(
                  sandbox: session.sandbox,
                  onBack: () {},
                  onStage: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await pumpUntilFound(tester, find.byKey(const Key('files-card-shot.png')));

    final scrollable = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const Key('files-type-chips-list')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0),
        reason: '类别 badge 应当溢出可滚');
    expect(scrollable.position.pixels, 0);

    // 鼠标滚轮（纵向滚轮 → 横向滚动）。
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    pointer.hover(tester.getCenter(find.byKey(const Key('files-type-chips'))));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await tester.pump();
    final afterWheel = scrollable.position.pixels;
    expect(afterWheel, greaterThan(0), reason: '滚轮应横向滚动类别 chips');

    // 拖动（触屏 / 鼠标拖）从最左往后滚。
    scrollable.position.jumpTo(0);
    await tester.pump();
    await tester.drag(
      find.byKey(const Key('files-type-chips')),
      const Offset(-100, 0),
    );
    await tester.pump();
    expect(scrollable.position.pixels, greaterThan(0),
        reason: '拖动应横向滚动类别 chips');
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认不看「代码」类文件（无代码导航项）', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    await pumpHome(tester, state);
    await openChat(tester);
    await tester.tap(find.byKey(const Key('chat-files-toggle')));
    await pumpUntilFound(tester, find.byKey(const Key('files-card-report.md')));

    expect(find.byKey(const Key('files-card-plot.py')), findsNothing);
    expect(find.byKey(const Key('files-nav-code')), findsNothing);
    expect(cardCount(tester), 3);
  });

  testWidgets('项目配置打开「显示代码文件」后列出代码', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(
      () async => state = await buildState(showCodeFiles: true),
    );
    await pumpHome(tester, state);
    await openChat(tester);
    await tester.tap(find.byKey(const Key('chat-files-toggle')));
    await pumpUntilFound(tester, find.byKey(const Key('files-card-report.md')));

    expect(find.byKey(const Key('files-card-plot.py')), findsOneWidget);
    expect(find.byKey(const Key('files-nav-code')), findsOneWidget);
    expect(cardCount(tester), 4);
  });

  testWidgets('只有代码类文件（默认不看）⇒ 空态提示去项目配置打开', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(
      () async => state = await buildState(files: <String>['plot.py']),
    );
    await pumpHome(tester, state);
    await openChat(tester);
    await tester.tap(find.byKey(const Key('chat-files-toggle')));
    await pumpUntilFound(tester, find.byKey(const Key('files-empty-title')));

    expect(find.text('只找到代码类文件（1 个）'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('files-empty-detail'))).data,
      contains('资源查看显示代码文件'),
    );
  });

  testWidgets('资源边栏：保持会话窗下浏览资源，可收起与预览', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    await pumpHome(tester, state);
    await openChat(tester);

    expect(find.byKey(const Key('files-sidebar-close')), findsNothing);
    await tester.tap(find.byKey(const Key('chat-files-sidebar-toggle')));
    await tester.pump();
    await pumpUntilFound(tester, find.byKey(const Key('files-card-report.md')));

    // 对话窗仍挂着（没切视图），边栏自带收起键、没有「返回对话」。
    expect(find.byType(SessionChatPanel), findsOneWidget);
    expect(find.byKey(const Key('chat-files-toggle')), findsOneWidget);
    expect(find.byKey(const Key('files-sidebar-close')), findsOneWidget);
    expect(find.byKey(const Key('chat-view-back')), findsNothing);
    expect(find.byKey(const Key('files-toolbar')), findsOneWidget);
    // 边栏宽度受限，工具条收成紧凑样式（单位切换键）。
    expect(find.byKey(const Key('files-mode-toggle')), findsOneWidget);
    expect(find.byKey(const Key('files-mode-grid-label')), findsNothing);
    expect(find.byKey(const Key('files-card-plot.py')), findsNothing);

    // 单击条目 → 预览弹窗（边栏没有右预览栏）。
    await tester.tap(find.byKey(const Key('files-card-shot.png')));
    await tester.pump();
    await pumpUntilFound(tester, find.byKey(const Key('files-overlay')));
    await tester.tap(find.byKey(const Key('files-overlay-close')));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('files-overlay')), findsNothing);

    // 收起边栏：回到纯对话。
    await tester.tap(find.byKey(const Key('files-sidebar-close')));
    await tester.pump();
    expect(find.byKey(const Key('files-sidebar-close')), findsNothing);
    expect(find.byKey(const Key('files-toolbar')), findsNothing);
    expect(find.byType(SessionChatPanel), findsOneWidget);
  });

  group('内置预览（图片 / 视频 / 音频 / md / 文本）', () {
    const md = '# 标题一\n\n段落正文 hello-md\n';

    Future<void> openFiles(WidgetTester tester, AppState state) async {
      await pumpHome(tester, state);
      await openChat(tester);
      await tester.tap(find.byKey(const Key('chat-files-toggle')));
      await pumpUntilFound(tester, find.byKey(const Key('files-card-report.md')));
    }

    testWidgets('md 用 markdownView 渲染（不是原始井号）', (tester) async {
      tester.view.physicalSize = const Size(1700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late AppState state;
      await tester.runAsync(
        () async => state = await buildState(
          extra: const <String>['video.mp4', 'voice.mp3'],
          contents: const <String, String>{'report.md': md},
        ),
      );
      await openFiles(tester, state);

      await tester.tap(find.byKey(const Key('files-card-report.md')));
      await tester.pump(const Duration(milliseconds: 400));
      // readTextPreview 是真实 I/O：要 pump + runAsync 交替推进。
      await pumpUntilFound(tester, find.textContaining('hello-md'));
      // 渲染后的标题与正文（原始 `# 标题一` 不该整行出现）。
      expect(find.text('# 标题一'), findsNothing);
      expect(find.textContaining('标题一'), findsWidgets);
    });

    testWidgets('文本/代码用等宽可选文本', (tester) async {
      tester.view.physicalSize = const Size(1700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late AppState state;
      await tester.runAsync(
        () async => state = await buildState(
          contents: const <String, String>{'plot.py': 'print("hi-code")\n'},
          showCodeFiles: true,
        ),
      );
      await openFiles(tester, state);

      await tester.tap(find.byKey(const Key('files-card-plot.py')));
      await tester.pump(const Duration(milliseconds: 400));
      await pumpUntilFound(tester, find.textContaining('hi-code'));
      expect(find.byType(SelectableText), findsWidgets);
    });

    testWidgets('图片舞台有界且不炸（InteractiveViewer）', (tester) async {
      tester.view.physicalSize = const Size(1700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late AppState state;
      await tester.runAsync(() async => state = await buildState());
      await openFiles(tester, state);

      await tester.tap(find.byKey(const Key('files-card-shot.png')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.byKey(const Key('files-preview')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('视频/音频进内置播放器（无 WebView 引擎时软降级）', (tester) async {
      tester.view.physicalSize = const Size(1700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late AppState state;
      await tester.runAsync(
        () async => state = await buildState(
          extra: const <String>['video.mp4', 'voice.mp3'],
        ),
      );
      await openFiles(tester, state);

      for (final name in <String>['video.mp4', 'voice.mp3']) {
        await tester.tap(find.byKey(Key('files-card-$name')));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        // 测试环境没有 WebView 平台实现 → 给提示卡而不是崩，元数据仍在。
        expect(find.text('元数据'), findsOneWidget, reason: name);
        expect(find.byKey(const Key('files-action-open')), findsOneWidget);
        expect(tester.takeException(), isNull, reason: name);
      }
    });

    // Linux 上内嵌 WebView 播媒体走 WebKitGTK 的 GBM/EGL 显卡路径；驱动不给力时
    // 它是 abort() 掉整个进程（Dart 抓不住）⇒ 舞台用「硬崩探针」兜底，
    // 见 lib/ui/widgets/file_preview_stage.dart 与 linux/runner/main.cc。
    testWidgets('探针位残留 ⇒ 不再建 WebView：提示卡 + 可重试', (tester) async {
      if (!Platform.isLinux) return;
      tester.view.physicalSize = const Size(1700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late AppState state;
      await tester.runAsync(
        () async => state = await buildState(extra: const <String>['video.mp4']),
      );
      await openFiles(tester, state);

      final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
      await tester.runAsync(
        () async => prefs.setBool(kMediaWebViewProbeKey, true),
      );

      await tester.tap(find.byKey(const Key('files-card-video.mp4')));
      await tester.pump(const Duration(milliseconds: 400));
      // 探针要读 SharedPreferences（真实异步）——假时钟里得用 runAsync 放行一次。
      await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
      await tester.pump();

      expect(find.textContaining('已暂停内置播放'), findsOneWidget);
      expect(find.byKey(const Key('media-preview-retry')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('files-preview')),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
        reason: '被挡住时不该留下永远转圈的加载态',
      );

      // 「重试内置播放」= 清位再走一次（这里回到加载/软降级，而不是继续拒绝）。
      await tester.tap(find.byKey(const Key('media-preview-retry')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(find.textContaining('已暂停内置播放'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('媒体舞台收尾后不留探针位（不误判成硬崩）', (tester) async {
      if (!Platform.isLinux) return;
      tester.view.physicalSize = const Size(1700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late AppState state;
      await tester.runAsync(
        () async => state = await buildState(extra: const <String>['video.mp4']),
      );
      await openFiles(tester, state);

      final prefs = (await tester.runAsync(SharedPreferences.getInstance))!;
      expect(prefs.getBool(kMediaWebViewProbeKey), isNot(true));

      await tester.tap(find.byKey(const Key('files-card-video.mp4')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(() async => Future<void>.delayed(Duration.zero));

      // 换到图片条目 ⇒ 媒体舞台 dispose ⇒ 位必须被清掉，否则下次启动会被误挡。
      await tester.tap(find.byKey(const Key('files-card-shot.png')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
      expect(prefs.getBool(kMediaWebViewProbeKey), isNot(true));
      expect(tester.takeException(), isNull);
    });

    testWidgets('覆盖层：长 md 自带滚动（不再 RenderFlex overflow）', (tester) async {
      tester.view.physicalSize = const Size(1700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final long = List<String>.generate(
        120,
        (i) => '第 $i 行正文内容，够长才能把舞台撑爆。\n',
      ).join('\n');

      late AppState state;
      await tester.runAsync(
        () async => state = await buildState(
          files: const <String>['shot.png', 'report.md', 'long.md'],
          contents: <String, String>{'long.md': long},
        ),
      );
      // 弹窗给舞台的是**有界**高度（约 792），120 行 md 不滚动必溢出。
      await pumpHome(tester, state);
      await openChat(tester);
      await tester.tap(find.byKey(const Key('chat-files-toggle')));
      await pumpUntilFound(tester, find.byKey(const Key('files-card-long.md')));

      // **双击**条目进弹窗（与用户报告同一条路径）。
      final card = find.byKey(const Key('files-card-long.md'));
      await tester.tap(card);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(card);
      await pumpUntilFound(tester, find.byKey(const Key('files-overlay')));
      // 正文是真实 I/O：pump + runAsync 交替推进，直到 md 渲染出来（GOTCHAS §14）。
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
        await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
      }
      await tester.pump();
      expect(find.textContaining('第 0 行正文内容'), findsWidgets);

      expect(
        find.descendant(
          of: find.byKey(const Key('files-overlay')),
          matching: find.byType(SingleChildScrollView),
        ),
        findsWidgets,
        reason: 'md / 正文要有自己的滚动容器',
      );
      expect(tester.takeException(), isNull, reason: '长 md 不许溢出');
      expect(find.textContaining('第 0 行正文内容'), findsWidgets);
    });

    testWidgets('覆盖层：预览动作进居中弹窗、→ 翻页、窄窗口退回整屏、Esc 关闭', (tester) async {
      tester.view.physicalSize = const Size(1700, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      late AppState state;
      await tester.runAsync(
        () async => state = await buildState(
          contents: const <String, String>{'report.md': md},
        ),
      );
      await openFiles(tester, state);

      // 选中后用动作条的「预览」进覆盖层（与双击同一条路径）。
      await tester.tap(find.byKey(const Key('files-card-report.md')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const Key('files-action-preview')));
      await tester.pump();
      await pumpUntilFound(tester, find.byKey(const Key('files-overlay')));

      final pos = find.byKey(const Key('files-overlay-pos'));
      expect(pos, findsOneWidget);

      // 桌面（1700×1000）= 居中弹窗：关闭键不该贴在窗口左缘。
      final close = find.byKey(const Key('files-overlay-close'));
      expect(tester.getTopLeft(close).dx, greaterThan(100),
          reason: '宽窗口下应是弹窗而不是整屏');
      expect(tester.getTopLeft(pos).dy, lessThan(tester.view.physicalSize.height - 100));
      final before = tester.widget<Text>(pos).data!;
      // 默认不看代码类文件（plot.py）：只剩 shot.png / img2.jpg / report.md。
      expect(RegExp(r'^[1-3] / 3$').hasMatch(before), isTrue, reason: before);

      await tester.tap(find.byKey(const Key('files-overlay-next')));
      await tester.pump();
      final after = tester.widget<Text>(pos).data!;
      expect(after, isNot(before), reason: '→ 应当在当前筛选结果里翻页');
      expect(int.parse(after.split(' ').first) ,
          int.parse(before.split(' ').first) + 1);

      // 头栏 ⤢：弹窗 ⇄ 整屏（这就是「把视频放大、还能退回来」的路径）。
      await tester.tap(find.byKey(const Key('files-overlay-maximize')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.getTopLeft(close).dx, lessThan(60), reason: '应整屏');
      // 整屏态下先 Esc = 还原而不是关窗（不能把人困在整屏里）。
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const Key('files-overlay')), findsOneWidget);
      expect(tester.getTopLeft(close).dx, greaterThan(100), reason: 'Esc 应退回弹窗');
      // 键盘 f 同样切换。
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.getTopLeft(close).dx, lessThan(60), reason: 'f 应切到整屏');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.getTopLeft(close).dx, greaterThan(100));

      // 窗口变窄（< kFilesOverlayDialogMinWidth）⇒ 同一个覆盖层退回整屏，
      // 不重新打开也能看到外壳切换。
      tester.view.physicalSize = const Size(700, 900);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getTopLeft(close).dx, lessThan(60),
          reason: '窄窗口下该贴边整屏');

      tester.view.physicalSize = const Size(1700, 1000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getTopLeft(close).dx, greaterThan(100),
          reason: '回到宽窗口又该是居中弹窗');
      expect(tester.takeException(), isNull);

      // Esc 关闭（不能用 pumpAndSettle：翻到的视频条目会挂着一个不结束的
      // 加载指示器 —— 它的 WebView .future 在假时钟里永不完成）。
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const Key('files-overlay')), findsNothing);
    });
  });

  group('三种空态文案', () {
    Future<void> pumpView(
      WidgetTester tester,
      AppState state,
      String sandbox,
    ) async {
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: MaterialApp(
            theme: testTheme(),
            home: Scaffold(
              body: SessionFilesView(
                sandbox: sandbox,
                onBack: () {},
                onStage: (_) {},
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('无工作目录（目录不存在）', (tester) async {
      late AppState state;
      await tester.runAsync(
        () async => state = await buildState(createSandbox: false),
      );
      final session = state.sessions.first;
      await pumpView(tester, state, session.sandbox);
      await pumpUntilFound(tester, find.byKey(const Key('files-empty-title')));
      expect(find.text('还没有可浏览的工作目录'), findsOneWidget);
      expect(
        find.byKey(const Key('files-empty-detail')),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('files-empty-detail'))).data,
        contains('工作目录不存在'),
      );
    });

    testWidgets('工作目录存在但没有产出文件', (tester) async {
      late AppState state;
      await tester.runAsync(
        () async => state = await buildState(files: <String>[]),
      );
      final session = state.sessions.first;
      await pumpView(tester, state, session.sandbox);
      await pumpUntilFound(tester, find.byKey(const Key('files-empty-title')));
      expect(find.text('这个会话还没有产出文件'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('files-empty-detail'))).data,
        contains('write_file'),
      );
    });

    testWidgets('筛选后为空', (tester) async {
      late AppState state;
      await tester.runAsync(() async => state = await buildState());
      final session = state.sessions.first;
      await pumpView(tester, state, session.sandbox);
      await pumpUntilFound(tester, find.byKey(const Key('files-card-shot.png')));

      await tester.enterText(find.byKey(const Key('files-search')), 'zzz-nope');
      await tester.pump();
      await pumpUntilFound(tester, find.text('没有匹配的文件'));
      expect(
        tester.widget<Text>(find.byKey(const Key('files-empty-detail'))).data,
        contains('zzz-nope'),
      );

      await tester.tap(find.byKey(const Key('files-clear-filter')));
      await tester.pump();
      await pumpUntilFound(tester, find.byKey(const Key('files-card-shot.png')));
    });
  });

  testWidgets('附件开关：默认隐藏 attachments/，打开后放行', (tester) async {
    tester.view.physicalSize = const Size(1700, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    late AppState state;
    await tester.runAsync(() async => state = await buildState());
    // 造一个上传附件（默认不该出现在产出里）。
    final session = state.sessions.first;
    await tester.runAsync(() async {
      final file = File('${session.sandbox}/attachments/upload.png');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('x');
    });

    await pumpHome(tester, state);
    await openChat(tester);
    await tester.tap(find.byKey(const Key('chat-files-toggle')));
    await pumpUntilFound(tester, find.byKey(const Key('files-card-shot.png')));

    expect(
      find.byKey(const Key('files-card-attachments/upload.png')),
      findsNothing,
    );

    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('files-attachments-switch')),
        matching: find.byType(Switch),
      ),
    );
    await tester.pump();
    await pumpUntilFound(
      tester,
      find.byKey(const Key('files-card-attachments/upload.png')),
    );
    // 默认不看代码类文件（plot.py）：3 个产出 + 1 个附件 = 4。
    expect(cardCount(tester), 4);
  });
}
