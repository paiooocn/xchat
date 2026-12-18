/// 扩展应用的读写层：定义（`apps.json`）与密钥保管库（`vault.json`）。
///
/// 分层纪律（不变量 2）：UI 不碰文件系统，全走这里。
/// 两个文件的**安全边界不同**：
/// * `apps.json` 可以导出/分享（只有 `${VAR}` 引用，见 `extensionExportPayload`）；
/// * `vault.json` 仅本机：不导出、不参与局域网同步、桌面端尽力 `chmod 600`（I5）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_paths.dart';
import '../core/json_utils.dart';
import '../models/extension_app.dart';
import '../models/extension_script.dart';
import 'atomic_file.dart';

/// 一次装载的结果。
class ExtensionStore {
  ExtensionStore({required this.apps, required this.vault});

  final List<ExtensionApp> apps;

  /// 变量名 → 值（等价于一份只在本地生效的 `.env`）。
  final Map<String, String> vault;

  /// 按 slug 查（slug 空时用 id，保证总能定位）。
  ExtensionApp? byId(String id) {
    for (final app in apps) {
      if (app.id == id) return app;
    }
    return null;
  }

  List<ExtensionApp> get enabledApps => apps.where((app) => app.enabled).toList();
}

/// 泄漏自检的一条命中（**只报变量名与位置，绝不回报值**）。
class ExtensionLeakHit {
  ExtensionLeakHit({
    required this.category,
    required this.location,
    required this.varNames,
  });

  /// 检查项名称（会话 XML / 日志 / 扩展定义）。
  final String category;

  /// 命中的文件（相对名）或说明。
  final String location;

  final List<String> varNames;
}

/// 自检报告。
class ExtensionLeakReport {
  ExtensionLeakReport({required this.checked, required this.hits, this.skipped = 0});

  /// 扫过的文件数。
  final int checked;

  final List<ExtensionLeakHit> hits;

  /// 因过大而跳过的文件数。
  final int skipped;

  bool get isClean => hits.isEmpty;

  String get summary => isClean
      ? '已扫描 $checked 个文件，未发现密钥明文。'
      : '已扫描 $checked 个文件，发现 ${hits.length} 处疑似密钥明文。';
}

class ExtensionRepository {
  ExtensionRepository(this.paths);

  final AppPaths paths;

  Future<ExtensionStore> load() async {
    return ExtensionStore(
      apps: await _readApps(),
      vault: await _readVault(),
    );
  }

  /// 保存定义。**写入前剥掉任何看起来像密钥的值**（防手改文件把值塞进定义里，
  /// 也防止未来某次改动不小心把解析结果写回去）。
  Future<void> saveApps(List<ExtensionApp> apps) async {
    final payload = <String, Object?>{
      'version': 1,
      'extensions': apps.map((app) => _sanitizedJson(app)).toList(),
    };
    await writeAtomic(
      paths.extensionAppsFile,
      const JsonEncoder.withIndent('  ').convert(payload),
    );
  }

  /// ---- 脚本化接口的脚本文件（`extensions/scripts/<appId>/<file>`）----

  /// 读一个脚本文件；不存在 / 读失败返回 `null`。
  Future<String?> readScript(String appId, String fileName) async {
    final safe = _safeScriptName(fileName);
    if (safe.isEmpty || appId.trim().isEmpty) return null;
    return _readText(p.join(paths.extensionScriptDir(appId), safe));
  }

  /// 写一个脚本文件（纯文本，原子写）。
  Future<void> saveScript(String appId, String fileName, String content) async {
    final safe = _safeScriptName(fileName);
    if (safe.isEmpty || appId.trim().isEmpty) return;
    final file = p.join(paths.extensionScriptDir(appId), safe);
    await Directory(p.dirname(file)).create(recursive: true);
    await writeAtomic(file, content);
  }

  /// 某扩展的全部脚本（文件名 → 内容）；导出与编辑器回读用。
  Future<Map<String, String>> loadScripts(String appId) async {
    final out = <String, String>{};
    if (appId.trim().isEmpty) return out;
    final dir = Directory(paths.extensionScriptDir(appId));
    try {
      if (!await dir.exists()) return out;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final content = await _readIfSmall(entity.path);
        if (content != null) out[p.basename(entity.path)] = content;
      }
    } catch (_) {
      // 读不了就当没有脚本（不影响定义加载）。
    }
    return out;
  }

  /// 删除某扩展的全部脚本目录（删扩展时清理）。
  Future<void> deleteScripts(String appId) async {
    if (appId.trim().isEmpty) return;
    try {
      final dir = Directory(paths.extensionScriptDir(appId));
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {
      // 清理失败不影响扩展删除。
    }
  }

  /// 写/刷新 `extensions/scripts/_lib/xchat_api.py` 并返回该目录（写进脚本 PYTHONPATH）。
  Future<String> ensureScriptLib() async {
    final dir = paths.extensionScriptLibDir;
    try {
      final file = p.join(dir, kXchatApiHelperModule);
      final existing = await _readText(file);
      if (existing != kXchatApiHelperSource) {
        await Directory(dir).create(recursive: true);
        await writeAtomic(file, kXchatApiHelperSource);
      }
    } catch (_) {
      // 写不了也把它当 PYTHONPATH 条目返回（宿主不因此失败）。
    }
    return dir;
  }

  static String _safeScriptName(String fileName) {
    final base = p.basename(fileName.trim().replaceAll('\\', '/'));
    if (base == '.' || base == '..') return '';
    return base.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
  }

  Future<void> saveVault(Map<String, String> vault) async {
    final payload = <String, Object?>{
      'vars': <String, String>{
        for (final entry in vault.entries)
          if (entry.key.trim().isNotEmpty) entry.key.trim(): entry.value,
      },
    };
    await writeAtomic(
      paths.extensionVaultFile,
      const JsonEncoder.withIndent('  ').convert(payload),
    );
    await _hardenVaultFile();
  }

  Future<void> setVaultValue(String name, String value) async {
    final vault = await _readVault();
    vault[name.trim()] = value;
    await saveVault(vault);
  }

  Future<void> clearVaultValue(String name) async {
    final vault = await _readVault();
    if (vault.remove(name.trim()) == null) return;
    await saveVault(vault);
  }

  Future<void> clearVaultValues(Iterable<String> names) async {
    final vault = await _readVault();
    for (final name in names) {
      vault.remove(name.trim());
    }
    await saveVault(vault);
  }

  /// 密钥槽位的值（保管库 ∪ 显式给的 env），只用于脱敏与自检。
  Future<Map<String, String>> secretValues({
    Map<String, String> env = const <String, String>{},
    Iterable<ExtensionApp>? apps,
  }) async {
    final vault = await _readVault();
    final out = <String, String>{};
    for (final entry in vault.entries) {
      if (slotValueIsConfigured(entry.value)) out[entry.key] = entry.value.trim();
    }
    for (final entry in env.entries) {
      if (slotValueIsConfigured(entry.value)) out[entry.key] = entry.value.trim();
    }
    // 只保留被某个扩展当作**密钥**声明的变量名（非密钥项如 base URL 不必脱敏）。
    final list = apps ?? await _readApps();
    final secretNames = <String>{
      for (final app in list)
        for (final slot in app.slots)
          if (slot.isSecret) slot.name,
    };
    if (secretNames.isEmpty) return const <String, String>{};
    return <String, String>{
      for (final entry in out.entries)
        if (secretNames.contains(entry.key)) entry.key: entry.value,
    };
  }

  /// 泄漏自检：在会话 XML / 日志 / 扩展定义里找已知 secret 的字面出现。
  ///
  /// 期望恒为 0 命中；命中即说明哪条路径漏了脱敏（这是设计 §3.3 的自证工具）。
  Future<ExtensionLeakReport> scanLeaks(Map<String, String> secrets) async {
    final needles = <String, String>{
      for (final entry in secrets.entries)
        if (entry.value.trim().length >= kExtRedactMinLength) entry.key: entry.value.trim(),
    };
    if (needles.isEmpty) {
      return ExtensionLeakReport(checked: 0, hits: const <ExtensionLeakHit>[]);
    }
    var checked = 0;
    var skipped = 0;
    final hits = <ExtensionLeakHit>[];
    final groups = <(String, Iterable<String>)>[
      ('会话 XML', _textFiles(paths.sessionsDir, const <String>{'.xml'})),
      ('日志', _textFiles(paths.logsDir, const <String>{'.log', '.txt'})),
      ('扩展定义', <String>[paths.extensionAppsFile]),
      ('扩展脚本', _scriptFiles(paths.extensionScriptsDir)),
    ];
    for (final (category, files) in groups) {
      for (final file in files) {
        final text = await _readIfSmall(file);
        if (text == null) {
          if (await File(file).exists()) skipped++;
          continue;
        }
        checked++;
        final names = <String>[
          for (final entry in needles.entries)
            if (text.contains(entry.value)) entry.key,
        ];
        if (names.isEmpty) continue;
        hits.add(ExtensionLeakHit(
          category: category,
          location: p.basename(file),
          varNames: names,
        ));
      }
    }
    return ExtensionLeakReport(checked: checked, hits: hits, skipped: skipped);
  }

  // ------------------------------------------------------------- 内部

  /// 落盘前的剥离：定义文件里不许出现密钥真值（I5）。
  Map<String, Object?> _sanitizedJson(ExtensionApp app) {
    final json = app.toJson();
    final slots = <Object?>[
      for (final entry in asList(json['slots']))
        () {
          final slot = Map<String, Object?>.from(asMap(entry));
          // 密钥项的默认值一律清空（读回时 also 不采信，双保险）。
          if (asBool(slot['secret'], fallback: true)) slot.remove('default');
          return slot;
        }(),
    ];
    json['slots'] = slots;
    return json;
  }

  List<String> _textFiles(String dir, Set<String> extensions) {
    try {
      final entities = Directory(dir).listSync(followLinks: false);
      return [
        for (final entity in entities)
          if (entity is File && extensions.contains(p.extension(entity.path).toLowerCase()))
            entity.path,
      ];
    } catch (_) {
      return const <String>[];
    }
  }

  /// 递归列脚本文件（扩展脚本目录下的所有文件）。
  List<String> _scriptFiles(String dir) {
    final out = <String>[];
    try {
      final root = Directory(dir);
      if (!root.existsSync()) return out;
      for (final entity in root.listSync(recursive: true, followLinks: false)) {
        if (entity is File) out.add(entity.path);
      }
    } catch (_) {
      // 忽略：扫不了就少扫几份。
    }
    return out;
  }

  Future<String?> _readIfSmall(String file) async {
    try {
      final f = File(file);
      if (!await f.exists()) return null;
      if (await f.length() > 8 * 1024 * 1024) return null;
      return await f.readAsString();
    } catch (_) {
      return null;
    }
  }

  Future<List<ExtensionApp>> _readApps() async {
    final text = await _readText(paths.extensionAppsFile);
    if (text == null) return <ExtensionApp>[];
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return <ExtensionApp>[]; // 坏文件退化成「没有扩展」，不能让应用起不来
    }
    final list = decoded is List ? decoded : asList(asMap(decoded)['extensions']);
    final apps = <ExtensionApp>[];
    final seen = <String>{};
    for (final entry in list) {
      final app = ExtensionApp.fromJson(entry);
      if (app == null) continue;
      if (!seen.add(app.id)) continue;
      apps.add(app);
    }
    return apps;
  }

  Future<Map<String, String>> _readVault() async {
    final text = await _readText(paths.extensionVaultFile);
    if (text == null) return <String, String>{};
    try {
      final decoded = jsonDecode(text);
      final raw = decoded is List ? asMap(decoded.first)['vars'] : asMap(decoded)['vars'];
      final vars = asMap(raw);
      return <String, String>{
        for (final entry in vars.entries)
          if (entry.key.trim().isNotEmpty) entry.key.trim(): entry.value?.toString() ?? '',
      };
    } catch (_) {
      return <String, String>{};
    }
  }

  Future<String?> _readText(String file) async {
    try {
      final f = File(file);
      if (!await f.exists()) return null;
      return await f.readAsString();
    } catch (_) {
      return null;
    }
  }

  /// POSIX 上把保管库权限收到 600。失败不报错（Android 共享存储上本来就没有
  /// POSIX 权限语义，UI 另有提示）。
  Future<void> _hardenVaultFile() async {
    if (Platform.isWindows) return;
    try {
      await Process.run('chmod', <String>['600', paths.extensionVaultFile]);
    } catch (_) {
      // 忽略：没有 chmod 也要能用。
    }
  }
}
