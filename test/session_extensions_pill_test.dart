import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/config_repository.dart';
import 'package:xchat/data/index_repository.dart';
import 'package:xchat/data/project_repository.dart';
import 'package:xchat/data/session_repository.dart';
import 'package:xchat/data/template_repository.dart';
import 'package:xchat/models/extension_app.dart';
import 'package:xchat/models/session.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/widgets/session_extensions_pill.dart';

import 'helpers/test_theme.dart';

/// 点一下后交替推进假时钟与真实事件循环（persistSession 是真实 I/O，GOTCHAS §14）。
Future<void> tapIO(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  for (var round = 0; round < 10; round++) {
    await tester.pump(const Duration(milliseconds: 40));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
  }
  await tester.pumpAndSettle();
}

/// 轮询磁盘上的会话，直到满足条件（写盘在假时钟 + 真实事件循环下完成时间不固定，
/// 固定 `Future.delayed` 会偶发读不到最新内容）。
Future<Session> waitPersisted(
  WidgetTester tester,
  AppState state,
  String sessionId,
  bool Function(Session session) check,
) async {
  Session? latest = await tester.runAsync(() => state.sessionRepository.read(sessionId));
  for (var round = 0; round < 80 && !check(latest!); round++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      latest = await state.sessionRepository.read(sessionId);
    });
  }
  await tester.pumpAndSettle();
  return latest!;
}

void main() {
  late Directory root;
  late AppPaths paths;
  late AppState state;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('xchat_ext_pill');
    paths = await AppPaths.init(overrideRoot: root.path);
  });

  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<AppState> buildState() async {
    final index = IndexRepository(paths);
    final s = AppState(
      paths: paths,
      configRepository: ConfigRepository(paths),
      sessionRepository: SessionRepository(paths, index),
      templateRepository: TemplateRepository(paths),
      projectRepository: ProjectRepository(paths, index),
      indexRepository: index,
    );
    await s.load();
    return s;
  }

  ExtensionApp appWithTool({
    required String id,
    required String slug,
    required String name,
    required String tool,
  }) =>
      ExtensionApp(
        id: id,
        slug: slug,
        name: name,
        executable: 'npx',
        tools: <ExtensionToolState>[ExtensionToolState(name: tool, enabled: true)],
      );

  testWidgets('输入栏「扩展应用」按钮：复选激活两个扩展 → 写进会话 <tools>；取消勾选即移除', (tester) async {
    late Session session;
    await tester.runAsync(() async {
      state = await buildState();
      await state.createExtension(appWithTool(
        id: 'a1',
        slug: 'amap',
        name: '高德地图',
        tool: 'maps_geo',
      ));
      await state.createExtension(appWithTool(
        id: 'a2',
        slug: 'qua',
        name: '问卷web',
        tool: 'admin_prompt',
      ));
      session = await state.createSession(title: '试扩展');
    });

    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          theme: testTheme(),
          home: Scaffold(body: Center(child: SessionExtensionsPill(session: session))),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 还没有激活任何扩展时按钮也在（用来激活）
    expect(find.byKey(const Key('session-extensions-pill')), findsOneWidget);
    expect(find.text('扩展应用'), findsOneWidget);

    // 打开弹层：两个扩展都在，都没勾
    await tapIO(tester, find.byKey(const Key('session-extensions-pill')));
    expect(find.byKey(const Key('session-extensions-panel')), findsOneWidget);
    expect(find.byKey(const Key('session-ext-app-a1')), findsOneWidget);
    expect(find.byKey(const Key('session-ext-app-a2')), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byKey(const Key('session-ext-enable-a1'))).value, isFalse);

    // 勾选第一个（可复选：再勾第二个）
    await tapIO(tester, find.byKey(const Key('session-ext-enable-a1')));
    expect(session.tools, contains('amap__maps_geo'));

    await tapIO(tester, find.byKey(const Key('session-ext-enable-a2')));
    expect(session.tools, containsAll(<String>['amap__maps_geo', 'qua__admin_prompt']));
    expect(find.text('已激活 1/1 个工具'), findsNWidgets(2));

    // 已激活的行上出现「临时停用」开关（会话级、不写 XML）
    expect(find.byKey(const Key('session-ext-temp-a1')), findsOneWidget);

    // 落盘：读回会话 XML 里工具名单也有（轮询等写盘队列跑完）
    final reloaded = await waitPersisted(
      tester,
      state,
      session.id,
      (s) => s.tools.contains('amap__maps_geo') && s.tools.contains('qua__admin_prompt'),
    );
    expect(reloaded.tools, containsAll(<String>['amap__maps_geo', 'qua__admin_prompt']));

    // 关掉弹层：按钮显示已激活的扩展数
    await tapIO(tester, find.widgetWithText(FilledButton, '完成'));
    expect(find.text('扩展应用 2'), findsOneWidget);

    // 再打开，取消勾选第一个 → 只移除它的工具
    await tapIO(tester, find.byKey(const Key('session-extensions-pill')));
    await tapIO(tester, find.byKey(const Key('session-ext-enable-a1')));
    expect(session.tools, isNot(contains('amap__maps_geo')));
    expect(session.tools, contains('qua__admin_prompt'));

    final reloaded2 = await waitPersisted(
      tester,
      state,
      session.id,
      (s) => !s.tools.contains('amap__maps_geo') && s.tools.contains('qua__admin_prompt'),
    );
    expect(reloaded2.tools, isNot(contains('amap__maps_geo')));
    expect(reloaded2.tools, contains('qua__admin_prompt'));
  });

  testWidgets('没有可用工具（没勾工具 / 缺密钥）的扩展不能激活，并给「去配置」', (tester) async {
    late Session session;
    await tester.runAsync(() async {
      state = await buildState();
      // 工具一个都没启用
      await state.createExtension(ExtensionApp(
        id: 'b1',
        slug: 'noTool',
        name: '没勾工具的扩展',
        executable: 'npx',
        tools: <ExtensionToolState>[ExtensionToolState(name: 't1', enabled: false)],
      ));
      // 引用了未解析的槽位（缺密钥）
      await state.createExtension(ExtensionApp(
        id: 'b2',
        slug: 'noKey',
        name: '缺密钥的扩展',
        executable: 'npx',
        args: const <String>[r'--k ${MISSING_KEY}'],
        tools: <ExtensionToolState>[ExtensionToolState(name: 't2', enabled: true)],
      ));
      session = await state.createSession(title: '试扩展');
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(
          theme: testTheme(),
          home: Scaffold(body: Center(child: SessionExtensionsPill(session: session))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tapIO(tester, find.byKey(const Key('session-extensions-pill')));

    // 没勾工具：checkbox 禁用 + 提示
    expect(
      tester.widget<Checkbox>(find.byKey(const Key('session-ext-enable-b1'))).onChanged,
      isNull,
    );
    expect(find.textContaining('还没有勾选工具'), findsOneWidget);

    // 缺密钥：可以勾（但会提醒），并给「去配置」
    expect(find.textContaining('缺环境变量：MISSING_KEY'), findsOneWidget);
    expect(find.byKey(const Key('session-ext-goto-config-b2')), findsOneWidget);
    expect(find.byKey(const Key('session-ext-app-b1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
