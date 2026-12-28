import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'storage_migration.dart';

const shareGroups = {
  'sessions': '会话',
  'notes': '笔记',
  'templates': '模板',
  'projects': '项目及工作文件',
  'sandboxs': '会话工作文件及附件',
  'skills': '技能',
};

bool safePart(String name) =>
    name.isNotEmpty &&
    !name.contains(RegExp(r'[/\\\x00]')) &&
    (!name.startsWith('.') || name == '.memory') &&
    !name.endsWith('.tmp') &&
    !name.endsWith('.part') &&
    !{
      'vault.json',
      'config.json',
      'local.properties',
      'node_modules',
      '__pycache__',
    }.contains(name.toLowerCase()) &&
    !RegExp(
      r'\.(pem|key|jks|keystore|p12)$',
      caseSensitive: false,
    ).hasMatch(name);

class SharedFolder extends ChangeNotifier with WidgetsBindingObserver {
  static final instance = SharedFolder();
  static const channel = MethodChannel('xchat/tree');
  late String root;
  late SharedPreferences prefs;
  String? tree;
  bool ready = false, busy = false, automatic = false;
  Set<String> groups = shareGroups.keys.toSet();
  String status = '';
  DateTime? last;
  Timer? _timer;
  final _cache = <String, String>{};

  Future<void> start(String path) async {
    root = path;
    prefs = await SharedPreferences.getInstance();
    tree = prefs.getString('share.tree');
    automatic = prefs.getBool('share.auto') ?? false;
    groups =
        prefs
            .getStringList('share.groups')
            ?.toSet()
            .intersection(shareGroups.keys.toSet()) ??
        groups;
    final time = prefs.getInt('share.last');
    if (time != null) last = DateTime.fromMillisecondsSinceEpoch(time);
    try {
      final data =
          jsonDecode(await File('$root/.share-state').readAsString()) as Map;
      if (tree != null && data['tree'] == tree) {
        _cache.addAll(Map<String, String>.from(data['files']));
      }
    } catch (_) {
      /* New folder or interrupted write. Protect unknown files. */
    }
    ready = true;
    WidgetsBinding.instance.addObserver(this);
    _schedule();
    notifyListeners();
    _tick();
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _schedule() {
    _timer?.cancel();
    if (automatic && tree != null) {
      _timer = Timer.periodic(const Duration(seconds: 30), (_) => _tick());
    }
  }

  void _tick() {
    if (automatic && tree != null && !busy && groups.isNotEmpty) {
      unawaited(sync(quick: true));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _schedule();
    if (state == AppLifecycleState.paused) _timer?.cancel();
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.paused) {
      _tick();
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy || !ready) return;
    busy = true;
    notifyListeners();
    try {
      await action();
    } catch (e) {
      status = '操作未完成，已保留本地数据。请检查授权和剩余空间。\n$e';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> _release(String uri) async {
    try {
      await channel.invokeMethod('release', {'tree': uri});
    } on PlatformException {
      /* Already revoked. */
    }
  }

  Future<void> select({bool disconnect = false}) => _run(() async {
    final picked = disconnect
        ? null
        : await channel.invokeMapMethod<String, dynamic>('pick');
    if (!disconnect && picked == null) return;
    final next = picked?['uri'] as String?;
    if (next != null && picked?['write'] != true) {
      if (next != tree) await _release(next);
      throw StateError('需要可写目录');
    }
    if (tree != next) {
      final old = tree;
      await setAuto(false);
      await prefs.remove('share.last');
      last = null;
      _cache.clear();
      if (next == null) {
        await prefs.remove('share.tree');
      } else {
        await prefs.setString('share.tree', next);
      }
      tree = next;
      if (old != null) await _release(old);
    }
    status = next == null ? '已解除授权，外部副本仍保留' : '已授权。确认同步内容后可开启自动同步。';
  });

  Future<void> setAuto(bool value) async {
    automatic = value;
    _schedule();
    notifyListeners();
    await prefs.setBool('share.auto', value);
    if (value) _tick();
  }

  Future<void> toggle(String name) async {
    if (!groups.remove(name)) groups.add(name);
    notifyListeners();
    await prefs.setStringList('share.groups', groups.toList());
  }

  Future<Map<String, dynamic>> _list(String uri, String? id) async =>
      (await channel.invokeMapMethod<String, dynamic>('list', {
        'tree': uri,
        'id': id,
      }))!;

  Future<void> Function(Set<String>)? onPull;

  Future<String?> _stamp(String path) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) throw StateError('文件类型变化 $path');
    final stat = await File(path).stat();
    return '${stat.modified.microsecondsSinceEpoch}:${stat.size}';
  }

  Future<void> sync({bool quick = false}) => _run(() async {
    final uri = tree!;
    var copied = 0, conflicts = 0;
    final pulled = <String>{};
    final seen = <String>{};

    Future<void> visit(Directory dir, String? parent) async {
      final children = await _list(uri, parent);
      final names = {...children.keys};
      if (await dir.exists()) {
        await for (final entry in dir.list(followLinks: false)) {
          names.add(p.basename(entry.path));
        }
      }
      final written = <String, String>{};
      for (final name in names) {
        if (!safePart(name) || (parent == null && !groups.contains(name))) {
          continue;
        }
        final path = p.join(dir.path, name);
        final rel = p.relative(path, from: root);
        final type = await FileSystemEntity.type(path, followLinks: false);
        final missing = type == FileSystemEntityType.notFound;
        final remote = children[name] as Map?;
        if (type == FileSystemEntityType.directory ||
            (missing && remote?['dir'] == true)) {
          if (remote != null && remote['dir'] != true) {
            conflicts++;
            continue;
          }
          // A removed local folder must not reappear from its backup.
          if (missing && _cache.keys.any((key) => key.startsWith('$rel/'))) {
            continue;
          }
          final id =
              remote?['id'] as String? ??
              (await channel.invokeMethod<String>('mkdir', {
                'tree': uri,
                'id': parent,
                'name': name,
              }))!;
          if (!seen.add(id) || seen.length > 10000) throw StateError('目录循环或过多');
          await visit(Directory(path), id);
          continue;
        }
        if (parent == null || (!missing && type != FileSystemEntityType.file)) {
          continue;
        }
        final previous = _cache[rel];
        if (missing && previous != null) continue;
        final local = await _stamp(path);
        if (remote != null) {
          final suffix = "|${remote['id']}|${remote['stamp']}";
          if (previous == '$local$suffix') continue;
          if (remote['dir'] == true) {
            conflicts++;
            continue;
          }
          if (missing || previous?.startsWith('$local|') == true) {
            final temp = await Directory(root).createTemp('.sync-');
            try {
              final f = File(p.join(temp.path, 'data'));
              await channel.invokeMethod('read', {
                'tree': uri,
                'id': remote['id'],
                'file': f.path,
              });
              await relocateXml(f, rel, root);
              if (await _stamp(path) != local) {
                conflicts++;
                continue;
              }
              await dir.create(recursive: true);
              await f.rename(path);
              pulled.add(rel);
              _cache[rel] = '${await _stamp(path)}$suffix';
            } finally {
              await temp.delete(recursive: true);
            }
            continue;
          }
          if (previous?.endsWith(suffix) != true) {
            conflicts++;
            continue;
          }
        }
        if (local == null) continue;
        await channel.invokeMethod('write', {
          'tree': uri,
          'id': remote?['id'] ?? parent,
          'name': remote == null ? name : null,
          'file': path,
        });
        written[name] = local;
        copied++;
      }
      if (written.isNotEmpty) {
        final updated = await _list(uri, parent);
        for (final item in written.entries) {
          final doc = updated[item.key] as Map?;
          if (doc == null) throw StateError('无法核对文件 ${item.key}');
          _cache[p.relative(p.join(dir.path, item.key), from: root)] =
              '${item.value}|${doc['id']}|${doc['stamp']}';
        }
      }
    }

    try {
      await visit(Directory(root), null);
    } finally {
      if (_cache.isNotEmpty && (copied > 0 || pulled.isNotEmpty)) {
        final temp = await File('$root/.share-state.tmp').writeAsString(
          jsonEncode({'tree': uri, 'files': _cache}),
          flush: true,
        );
        await temp.rename('$root/.share-state');
      }
      if (pulled.isNotEmpty) await onPull?.call(pulled);
    }
    if (quick && pulled.isEmpty && copied == 0 && conflicts == 0) return;
    last = DateTime.now();
    await prefs.setInt('share.last', last!.millisecondsSinceEpoch);
    status = '已上传 $copied 个文件，下载 ${pulled.length} 个文件，跳过 $conflicts 个冲突';
  });

  Future<void> restore(
    Future<void> Function() refresh, {
    bool legacy = false,
  }) => _run(() async {
    final picked = await channel.invokeMapMethod<String, dynamic>('pick');
    if (picked == null) return;
    final uri = picked['uri'] as String;
    var copied = 0, skipped = 0;
    final seen = <String>{};
    Future<void> visit(Directory dir, String? parent) async {
      final children = await _list(uri, parent);
      for (final item in children.entries) {
        final name = item.key;
        final doc = item.value as Map;
        final id = doc['id'] as String;
        final folder = doc['dir'] == true;
        final config =
            legacy && parent == null && name == 'config.json' && !folder;
        if (!config &&
            (!safePart(name) ||
                (parent == null && (!folder || !groups.contains(name))))) {
          continue;
        }
        final path = p.join(dir.path, name);
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (folder &&
            (type == FileSystemEntityType.directory ||
                type == FileSystemEntityType.notFound)) {
          if (!seen.add(id) || seen.length > 10000) throw StateError('目录循环或过多');
          await Directory(path).create();
          await visit(Directory(path), id);
        } else if (!folder &&
            (type == FileSystemEntityType.notFound ||
                (config && type == FileSystemEntityType.file))) {
          final temp = await Directory(root).createTemp('.import-');
          try {
            final f = File('${temp.path}/data');
            await channel.invokeMethod('read', {
              'tree': uri,
              'id': id,
              'file': f.path,
            });
            if (config) {
              if (jsonDecode(await f.readAsString()) is! Map) {
                throw const FormatException('无效配置');
              }
              if (await File(path).exists()) {
                await File(path).copy(
                  '$root/.config-${DateTime.now().millisecondsSinceEpoch}.bak',
                );
              }
            } else {
              await relocateXml(f, p.relative(path, from: root), root);
              if (await File(path).exists()) {
                skipped++;
                continue;
              }
            }
            await f.rename(path);
            copied++;
          } finally {
            await temp.delete(recursive: true);
          }
        } else {
          skipped++;
        }
      }
    }

    try {
      await visit(Directory(root), null);
    } finally {
      if (uri != tree) await _release(uri);
      if (copied > 0) await refresh();
    }
    status = '导入 $copied 个文件，跳过 $skipped 个同名文件。请重启应用以加载全部数据。';
  });
}
