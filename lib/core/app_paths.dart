import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'storage_migration.dart';
import 'ids.dart';

/// Resolves and creates the on-disk layout under the data root.
///
/// Android uses internal storage. Shared copies go through SAF.
/// Desktop: `~/Documents/XChat`.
///
/// ```
/// <root>/
///   config.json
///   sessions/                 default sandbox for session files (<uuid>.xml)
///   templates/                session templates
///   notes/                    Markdown notes (<id>.md, front-matter + body)
///   scripts/                  webview page-extraction scripts (<id>.json)
///   logs/
///   sandboxs/                 per-session working dirs
///   projects/                 project files + working dirs
/// ```
class AppPaths {
  AppPaths._(this._root);

  final String _root;
  String get root => _root;
  late final String installationId;

  static const _rootKey = 'xchat_root';
  static AppPaths? _instance;

  static AppPaths get instance {
    final value = _instance;
    if (value == null) {
      throw StateError('AppPaths.init() must be called before use');
    }
    return value;
  }

  static bool get isReady => _instance != null;

  /// Resolves the data root and creates its layout.
  ///
  /// Candidates are tried in order — explicit override, persisted desktop root,
  /// default, private fallbacks — and the first one that can be created and
  /// written wins. This must never throw: a broken/unavailable root (missing
  /// dir, unmounted storage, missing permission, ...) has to degrade to a
  /// usable fallback instead of aborting `main()` before `runApp`, which would
  /// leave the app permanently unstartable as long as the bad root is stored.
  static Future<AppPaths> init({String? overrideRoot}) async {
    final prefs = await SharedPreferences.getInstance();
    final override = overrideRoot?.trim();
    final stored = Platform.isAndroid ? null : prefs.getString(_rootKey)?.trim();
    final hasStored = stored != null && stored.isNotEmpty;

    AppPaths? paths = await _firstUsable(<String>[
      if (override != null && override.isNotEmpty) p.normalize(override),
      if (stored != null && stored.isNotEmpty) p.normalize(stored),
    ]);
    paths ??= await _defaultPaths();
    var installation = prefs.getString('xchat_installation_id');
    if (installation == null) {
      installation = newId();
      await prefs.setString('xchat_installation_id', installation);
    }
    paths.installationId = installation;
    _instance = paths;
    if (override == null || override.isEmpty) {
      await paths._migrateLegacy(hasStored);
    }
    return paths;
  }

  /// Stage the next process's root. Existing repositories/controllers keep an
  /// immutable root until shutdown, so queued work and writes never migrate
  /// mid-operation. An empty input restores the platform default on restart.
  ///
  /// The directory is created and write-probed *before* the choice is persisted,
  /// so a failed switch can never be stored and poison the next startup.
  static Future<void> setRoot(String root) async {
    final prefs = await SharedPreferences.getInstance();
    final trimmed = root.trim();
    final AppPaths paths;
    if (trimmed.isEmpty) {
      paths = await _defaultPaths();
    } else {
      paths = AppPaths._(p.normalize(trimmed));
      await paths._prepare();
    }
    if (trimmed.isEmpty) {
      await prefs.remove(_rootKey);
    } else {
      await prefs.setString(_rootKey, paths.root);
    }
  }

  String get skillsDir => p.join(root, 'skills');
  String get agentWorkspacesDir => p.join(root, 'workspaces');
  String get agentsDir => p.join(root, 'agents');
  String get sessionsDir => p.join(root, 'sessions');
  String get templatesDir => p.join(root, 'templates');
  String get logsDir => p.join(root, 'logs');

  /// Page-extraction scripts (`<id>.json`), shared across sessions.
  String get scriptsDir => p.join(root, 'scripts');

  /// Base directory for per-session working dirs (`sandboxs/{session_id}`).
  String get sandboxesDir => p.join(root, 'sandboxs');

  /// Base directory for projects (`projects/{project_id}.xml` + dirs).
  String get projectsDir => p.join(root, 'projects');

  /// Base directory for Markdown notes (`notes/{id}.md`).
  String get notesDir => p.join(root, 'notes');

  /// Runtime area for the bundled Python (packages, pip cache) — kept out of
  /// the app bundle so upgrades never drop user-installed libraries.
  String get runtimeDir => p.join(root, 'runtime');

  /// Where `pip install --target` puts the third-party libraries.
  String get pythonPackagesDir => p.join(runtimeDir, 'pypkgs');

  /// pip download cache (keeps `$HOME/.cache` clean).
  String get pipCacheDir => p.join(runtimeDir, 'pip-cache');
  String get configFile => p.join(root, 'config.json');

  /// Catalog index of sessions/projects (active + archived).
  String get indexFile => p.join(root, 'index.json');

  /// 用户维护的 AI 专长库（内置库的覆盖/新增/删除；见 ExpertiseRepository）。
  String get expertiseFile => p.join(root, 'expertises.json');

  /// 扩展应用（外部 API / MCP）：定义、保管库、日志。
  ///
  /// `vault.json` 里是密钥真值 —— **不参与导出与同步**，桌面端尽力 chmod 600。
  String get extensionsDir => p.join(root, 'extensions');

  /// 扩展定义（只有 `${VAR}` 引用，不含任何值）。
  String get extensionAppsFile => p.join(extensionsDir, 'apps.json');

  /// 具名变量保管库（等价于一份只在本地生效的 `.env`）。
  String get extensionVaultFile => p.join(extensionsDir, 'vault.json');

  /// 扩展应用的脚本化接口（Python 脚本）：`extensions/scripts/<appId>/<tool>.py`。
  String get extensionScriptsDir => p.join(extensionsDir, 'scripts');
  String extensionScriptDir(String appId) => p.join(extensionScriptsDir, appId);

  /// 扩展脚本共享库目录（`xchat_api.py` helper，写进脚本的 PYTHONPATH）。
  String get extensionScriptLibDir => p.join(extensionScriptsDir, '_lib');

  /// shell 用的 Python 命令包装器（保证 `python` / `python3` / `pip` 都命中
  /// 宿主选定的解释器，登录 shell 重写 PATH 也还能用）。
  String get pythonBinDir => p.join(runtimeDir, 'pybin');

  /// Cached models.dev provider/model catalog snapshot.
  String get modelsDevFile => p.join(root, 'models_dev.json');

  String sessionFile(String id) => p.join(sessionsDir, '$id.xml');
  String templateFile(String id) => p.join(templatesDir, '$id.xml');
  String projectFile(String id) => p.join(projectsDir, '$id.xml');

  /// On-disk path of a Markdown note.
  String noteFile(String id) => p.join(notesDir, '$id.md');

  /// On-disk path of a page-extraction script.
  String scriptFile(String id) => p.join(scriptsDir, '$id.json');

  /// Default working dir for a standalone session.
  String sessionSandboxDir(String id) => p.join(sandboxesDir, id);

  /// Default (and inherited) working dir for a project.
  String projectSandboxDir(String id) => p.join(projectsDir, id);

  /// Resolves a user-supplied sandbox path to an absolute one.
  ///
  /// A relative path is anchored at `projects/`, so `foo/bar` always means
  /// `<root>/projects/foo/bar`. An empty input is returned unchanged.
  String resolveSandbox(String sandbox) {
    final raw = sandbox.trim();
    if (raw.isEmpty) return raw;
    if (p.isAbsolute(raw)) return p.normalize(raw);
    return p.normalize(p.join(projectsDir, raw));
  }

  Future<void> ensureDirs() async {
    for (final dir in <String>[
      root,
      sessionsDir,
      templatesDir,
      scriptsDir,
      logsDir,
      sandboxesDir,
      projectsDir,
      notesDir,
      extensionsDir,
      runtimeDir,
    ]) {
      final d = Directory(dir);
      if (!await d.exists()) {
        await d.create(recursive: true);
      }
    }
  }

  /// First candidate that can be created and written, or `null` when none is
  /// usable. Never throws.
  static Future<AppPaths?> _firstUsable(List<String> candidates) async {
    Object? lastError;
    String? previous;
    for (final root in candidates) {
      if (root.isEmpty || root == previous) continue;
      previous = root;
      final candidate = AppPaths._(root);
      try {
        await candidate._prepare();
        return candidate;
      } catch (error) {
        lastError = error;
      }
    }
    debugPrint('AppPaths: 数据目录均不可用 ($lastError)');
    return null;
  }

  /// Best default root — private → emergency. Never throws; as a very
  /// last resort an unprobed system-temp root keeps startup alive.
  static Future<AppPaths> _defaultPaths() async {
    final paths = await _firstUsable(await _defaultRoots()) ??
        await _firstUsable(<String>[await _emergencyRoot()]);
    return paths ?? AppPaths._(p.join(Directory.systemTemp.path, 'XChat'));
  }

  static Future<List<String>> _defaultRoots() async {
    final roots = <String>[];
    try {
      final docs = await getApplicationDocumentsDirectory();
      roots.add(p.join(docs.path, 'XChat'));
    } catch (_) {
      // Ignore — the emergency root still applies.
    }
    return roots;
  }

  static Future<String> _emergencyRoot() async {
    try {
      final tmp = await getTemporaryDirectory();
      return p.join(tmp.path, 'XChat');
    } catch (_) {
      // Plugin unavailable (e.g. unit tests) — try the next option.
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      return p.join(docs.path, 'XChat');
    } catch (_) {
      return p.join(Directory.systemTemp.path, 'XChat');
    }
  }

  /// Creates the layout and proves the root is actually writable.
  Future<void> _prepare() async {
    await ensureDirs();
    final probe = File(p.join(root, '.write_probe'));
    await probe.writeAsString(DateTime.now().toIso8601String(), flush: true);
    await probe.delete();
  }

  /// Recover the old permission-free fallback. Keep the original intact.
  /// Public storage requires user selection through the system picker.
  Future<void> _migrateLegacy(bool hasStoredRoot) async {
    if (hasStoredRoot || kIsWeb || !Platform.isAndroid) return;
    try {
      if (await File(configFile).exists() ||
          await File(indexFile).exists() ||
          !await Directory(sessionsDir).list().isEmpty) {
        return;
      }
      final ext = await getExternalStorageDirectory();
      if (ext == null) return;
      final legacy = Directory(p.join(p.dirname(ext.path), 'app_flutter'));
      if (!await legacy.exists() || p.equals(root, legacy.path)) return;
      await for (final entry in legacy.list(followLinks: false)) {
        final name = p.basename(entry.path);
        if (name == 'index.json') continue; // Rebuild with new absolute paths.
        await _copyTree(entry,p.join(root, name));
      }
    } catch (error) {
      debugPrint('AppPaths: 旧数据迁移失败: $error');
    }
  }

  Future<void> _copyTree(FileSystemEntity from, String to) async {
    if (from is Directory) {
      await Directory(to).create(recursive: true);
      await for (final entry in from.list(followLinks: false)) {
        await _copyTree(entry, p.join(to, p.basename(entry.path)));
      }
    } else if (from is File) {
      if (await File(to).exists()) return;
      final file = await from.copy(to);
      await relocateXml(file, p.relative(to, from: root),root);
    }
  }
}
