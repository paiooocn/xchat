import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'core/app_activity.dart';
import 'core/app_brand.dart';
import 'core/app_paths.dart';
import 'core/shared_folder.dart';
import 'core/window_prefs.dart';
import 'data/config_repository.dart';
import 'data/index_repository.dart';
import 'data/project_repository.dart';
import 'data/session_repository.dart';
import 'data/template_repository.dart';
import 'models/app_config.dart';
import 'state/app_state.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Foreground/background bookkeeping: drives the stream idle watchdog (it must
  // not count suspended time) and the "interrupted in background" hint.
  AppActivity.instance.attach();
  final paths = await AppPaths.init();
  final index = IndexRepository(paths);
  final state = AppState(
    paths: paths,
    configRepository: ConfigRepository(paths),
    sessionRepository: SessionRepository(paths, index),
    templateRepository: TemplateRepository(paths),
    projectRepository: ProjectRepository(paths, index),
    indexRepository: index,
  );
  try {
    await state.load();
  } catch (error) {
    // Startup must survive an unreadable/broken data root or file; the user can
    // pick a working directory from the settings page.
    debugPrint('启动加载数据失败: $error');
  }

  if (Platform.isAndroid) {
    SharedFolder.instance.onPull = (files) async {
      if (files.any((f) => f.startsWith('templates/'))) {
        await state.refreshTemplates();
      }
      if (files.any(
        (f) =>
            f.startsWith('notes/') ||
            RegExp(r'^(projects|sessions)/[^/]+\.xml$').hasMatch(f),
      )) {
        await index.rebuild();
        await state.refreshAfterSync(
          files
              .where((f) => f.startsWith('sessions/'))
              .map((f) => f.substring(9).replaceFirst(RegExp(r'\.xml$'), '')),
        );
        await state.refreshNotes();
      }
    };
    await SharedFolder.instance.start(paths.root);
  }

  // Desktop only: restore the user-selected window size on launch. Applied in
  // two stages on purpose — once here (best effort before the window is
  // mapped) and again on the first frame, where the resize cannot be dropped
  // by GTK/WM (see core/window_prefs.dart).
  if (isDesktopWindow) {
    await _showWindow(state.config.windowSize);
  }

  runApp(
    ChangeNotifierProvider<AppState>.value(
      value: state,
      child: XChatApp(customFrame: _customFrame),
    ),
  );

  if (isDesktopWindow) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(applyWindowSize(state.config.windowSize));
    });
  }
}

bool get _customFrame => Platform.isLinux || Platform.isWindows;

Future<void> _showWindow(String value) async {
  await windowManager.ensureInitialized();
  final size = parseWindowSize(value) ?? (width: 1280, height: 720);
  final options = WindowOptions(
    size: Size(size.width.toDouble(), size.height.toDouble()),
    minimumSize: kMinimumWindowSize,
    center: true,
    title: kAppBrandName,
    titleBarStyle: _customFrame ? TitleBarStyle.hidden : TitleBarStyle.normal,
  );
  // Never await this before `runApp`: the callback fires only once the engine
  // is ready to show, which requires the widget tree to have been built.
  unawaited(
    windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.show();
      await windowManager.focus();
    }),
  );
}
