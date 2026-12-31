import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llm_api/llm_api.dart' as llm;
import '../../llm/outbound_adapter.dart';
import '../../models/session.dart';
import '../../models/provider_config.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../data/atomic_file.dart';
import '../../core/ids.dart';

part 'prompt_builder.dart';

typedef _Json = Map<String, dynamic>;
final _id = RegExp(r'^[a-z][a-z0-9.]{0,63}$');
final _key = RegExp(r'^[a-zA-Z0-9_-]{1,128}$');
final _version = RegExp(r'^[0-9]+\.[0-9]+\.[0-9]+$');
final _token = RegExp(r'\{\{([a-zA-Z][a-zA-Z0-9_]*)\}\}');
String _hash(String text) => sha256.convert(utf8.encode(text)).toString();
Never _bad(String message) => throw FormatException(message);
String _safeKey(String value) =>
    _key.hasMatch(value) ? value : _bad('版本或任务 ID 无效');

class PromptModule {
  PromptModule._(
    this.meta,
    this.text, [
    this.config = const {},
    this.compatible = true,
  ]);
  final Map<String, dynamic> meta, config;
  final bool compatible;
  final String text;
  String get id => meta['id'] as String;
  String get suggestion => meta['suggestedAppend'] as String? ?? '';
  String get layer => meta['layer'] as String;
  String get version => meta['version'] as String;
  bool get editable => meta['editable'] == true;
  List<String> get variables => (meta['variables'] as List).cast<String>();
  String get mode => config['mode'] as String? ?? 'builtin';
  String get custom => config['content'] as String? ?? '';
  String get baseText => config['baseText'] as String? ?? text;
  String get effective => !compatible
      ? text
      : switch (mode) {
          'append' when custom.isNotEmpty => '$text\n$custom',
          'replace' => custom,
          _ => text,
        };
  void validate(String value, {bool required = true}) {
    if (value.trim().isEmpty ||
        value.length > (meta['maxLength'] as int) ||
        value.contains('\x00')) {
      _bad('$id：模板为空、过长或含控制字符');
    }
    final uses = _token.allMatches(value).map((m) => m.group(1)!).toSet();
    final plain = value.replaceAll(_token, '');
    if (plain.contains('{{') ||
        plain.contains('}}') ||
        uses.difference(variables.toSet()).isNotEmpty ||
        required && !uses.containsAll(variables)) {
      _bad('$id：变量不兼容（允许：${variables.join(', ')}）');
    }
  }

  String render([Map<String, String> values = const {}]) =>
      effective.replaceAllMapped(
        _token,
        (m) => values[m[1]!] ?? _bad('$id：缺少变量 ${m[1]}'),
      );
}

class PromptSnapshot {
  PromptSnapshot._(
    this.packageVersion,
    this.revision,
    this.modules,
    this.warnings,
    this._overrides,
  );
  final String packageVersion, revision;
  final Map<String, PromptModule> modules;
  final Map<String, String> warnings;
  final _Json _overrides;
  String render(String id, [Map<String, String> values = const {}]) =>
      (modules[id] ?? _bad('缺少模板：$id')).render(values);
  List<MapEntry<String, String>> preview(
    String role, {
    bool pending = false,
    bool remote = false,
    bool repairing = false,
  }) => PromptBuilder(
    this,
  ).preview(role, pending: pending, remote: remote, repairing: repairing);
  _Json _serialize() => {
    'schemaVersion': 1,
    'packageVersion': packageVersion,
    'revision': revision,
    'assets': [
      for (final m in modules.values) {...m.meta, 'text': m.text},
    ],
    'overrides': _overrides,
  };
}

/// All disk state is scoped to the data root captured at construction. Pins
/// contain template sources only (no workspace content or permission grants).
class PromptStore {
  PromptStore(String dataRoot, {AssetBundle? bundle})
    : root = p.normalize(p.absolute(dataRoot)),
      bundle = bundle ?? rootBundle;
  final String root;
  final AssetBundle bundle;
  String get directory => p.join(root, 'agent', 'prompts');
  static const prefix = 'assets/agent/prompts/';
  static final _catalogs = Expando<Future<_Json>>();
  static final Map<String, Future<void>> _locks = {};
  Future<T> _serial<T>(Future<T> Function() action) {
    final result = (_locks[root] ?? Future.value()).then((_) => action());
    final done = result.then<void>((_) {}, onError: (Object _) {});
    _locks[root] = done;
    done.whenComplete(() {
      if (identical(_locks[root], done)) _locks.remove(root);
    });
    return result;
  }

  Future<_Json> _catalog() => _catalogs[bundle] ??= _load();
  Future<_Json> _load() async {
    final manifest =
        jsonDecode(await bundle.loadString('${prefix}manifest.json')) as _Json;
    if (manifest['schemaVersion'] != 1 ||
        !_version.hasMatch(manifest['packageVersion'] as String)) {
      _bad('不兼容的内置提示词包');
    }
    final rows = <Map<String, dynamic>>[];
    for (final raw in (manifest['modules'] as List).cast<_Json>()) {
      final path = raw['path'];
      if (path is! String ||
          !RegExp(
            r'^(common|roles|workflows|decision)/[a-z0-9.]+\.md$',
          ).hasMatch(path)) {
        _bad('模板路径无效');
      }
      final body = await bundle.loadString('$prefix$path');
      rows.add({...raw, 'text': body.replaceFirst(RegExp(r'\r?\n$'), '')});
    }
    return {
      'schemaVersion': 1,
      'packageVersion': manifest['packageVersion'],
      'assets': rows,
    };
  }

  PromptSnapshot _build(_Json source, _Json config) {
    if (source['schemaVersion'] != 1 || config['schemaVersion'] != 1) {
      _bad('不兼容的配置格式');
    }
    final version = source['packageVersion'] as String;
    if (!_version.hasMatch(version)) _bad('版本号无效');
    final rows = (source['assets'] as List).cast<_Json>();
    final overrides = Map<String, dynamic>.from(
      config['overrides'] as Map? ?? {},
    );
    final modules = <String, PromptModule>{}, warnings = <String, String>{};
    for (final row in rows) {
      final id = row['id'] as String;
      if (!_id.hasMatch(id) ||
          modules.containsKey(id) ||
          !_version.hasMatch(row['version'] as String) ||
          row['maxLength'] is! int ||
          (row['maxLength'] as int) > 32768 ||
          !{'L0', 'L1', 'L2', 'decision'}.contains(row['layer']) ||
          row['editable'] is! bool ||
          row['layer'] == 'L0' && row['editable'] == true ||
          row['layer'] == 'decision' && row['editable'] == true) {
        _bad('模板元数据无效：$id');
      }
      final info = {...row}..remove('text');
      final base = PromptModule._(info, row['text'] as String);
      base.validate(base.text);
      var module = base;
      if (overrides.containsKey(id)) {
        final o = overrides[id];
        if (o is Map<String, dynamic>) {
          final m = PromptModule._(info, base.text, o);
          try {
            if (!base.editable ||
                o['content'] is! String ||
                o['baseText'] is! String ||
                o['baseVersion'] is! String ||
                !{'append', 'replace'}.contains(o['mode'])) {
              _bad('定制格式或可编辑范围无效');
            }
            if ((o['baseVersion'] as String).split('.').first !=
                m.version.split('.').first) {
              _bad('主版本不兼容');
            }
            m.validate(m.custom, required: m.mode == 'replace');
            m.validate(m.effective);
            module = m;
            if (m.mode == 'replace' &&
                (m.baseText != base.text || o['baseVersion'] != base.version)) {
              warnings[id] = '上游版本已更新；已保留替换内容，可比较内置差异。';
            }
          } on FormatException catch (e) {
            if (o['content'] is String &&
                o['baseText'] is String &&
                o['mode'] is String) {
              module = PromptModule._(info, base.text, o, false);
            }
            warnings[id] = '已保留原稿并使用内置版本：${e.message}';
          }
        } else {
          warnings[id] = '定制格式不兼容；保留原稿并使用内置版本。';
        }
      }
      modules[id] = module;
    }
    final visiting = <String>{}, visited = <String>{};
    void visit(String id) {
      if (visited.contains(id)) return;
      if (!visiting.add(id) || !modules.containsKey(id)) _bad('模块依赖缺失或循环：$id');
      for (final dep in (modules[id]!.meta['depends'] as List).cast<String>()) {
        visit(dep);
      }
      visiting.remove(id);
      visited.add(id);
    }

    for (final id in modules.keys) {
      visit(id);
    }
    for (final key in overrides.keys.where((k) => !modules.containsKey(k))) {
      warnings[key] = '此模块已移除，定制原稿保留。';
    }
    return PromptSnapshot._(
      version,
      _safeKey(config['revision'] as String? ?? 'builtin'),
      Map.unmodifiable(modules),
      Map.unmodifiable(warnings),
      overrides,
    );
  }

  /// Never follow a symlink from the application-owned state into another root.
  Future<File> _file(List<String> parts) async {
    var path = root;
    for (final component in ['agent', 'prompts', ...parts]) {
      path = p.join(path, component);
      if (await FileSystemEntity.type(path, followLinks: false) ==
          FileSystemEntityType.link) {
        _bad('提示词目录含符号链接');
      }
    }
    return File(path);
  }

  Future<_Json?> _read(List<String> path) async {
    final f = await _file(path);
    if (!await f.exists()) return null;
    if (await f.length() > 4 * 1024 * 1024) _bad('配置文件过大');
    return jsonDecode(await f.readAsString()) as _Json;
  }

  Future<void> _write(List<String> path, Object obj) async {
    final f = await _file(path);
    await _file([...path.take(path.length - 1), '${path.last}.tmp']);
    await f.parent.create(recursive: true);
    await writeAtomic(f.path, jsonEncode(obj));
  }

  static const _defaults = {
    'schemaVersion': 1,
    'revision': 'builtin',
    'overrides': <String, dynamic>{},
  };
  Future<PromptSnapshot> current() async {
    final catalog = await _catalog();
    final builtIn = _build(catalog, _defaults);
    PromptSnapshot fallback() => PromptSnapshot._(
      builtIn.packageVersion,
      builtIn.revision,
      builtIn.modules,
      {'config': '配置格式不兼容，已保留原文件并使用内置模板。'},
      const {},
    );
    try {
      final config = await _read(['current.json']);
      return config == null ? builtIn : _build(catalog, config);
    } on FormatException {
      return fallback();
    } on TypeError {
      return fallback();
    }
  }

  Future<void> _commit(_Json overrides) async {
    final old = await current();
    final rev = newId();
    final cfg = {'schemaVersion': 1, 'revision': rev, 'overrides': overrides};
    final next = _build(await _catalog(), cfg);
    if (old.warnings.containsKey('config')) {
      final backup = await _file(['recovery', '${newId()}.json']);
      await backup.parent.create(recursive: true);
      await (await _file(['current.json'])).copy(backup.path);
    }
    final oldPath = ['history', '${old.revision}.json'];
    if (!await (await _file(oldPath)).exists()) {
      await _write(oldPath, old._serialize());
    }
    await _write(['history', '$rev.json'], next._serialize());
    await _write(['current.json'], cfg);
  }

  Future<void> save(String id, String mode, String text) => _serial(() async {
    final before = await current();
    final m = before.modules[id] ?? _bad('模块不存在');
    if (!m.editable || !{'builtin', 'append', 'replace'}.contains(mode)) {
      _bad('此模块或模式不可编辑');
    }
    final values = {...before._overrides}..remove(id);
    if (mode != 'builtin') {
      m.validate(text, required: mode == 'replace');
      if (mode == 'append') m.validate('${m.text}\n$text');
      values[id] = {
        'mode': mode,
        'content': text,
        'baseVersion': m.version,
        'baseText': m.text,
      };
    }
    await _commit(values);
  });
  Future<List<String>> history() async {
    final dir = Directory((await _file(['history'])).path);
    if (!await dir.exists()) return [];
    final rows = <MapEntry<DateTime, String>>[];
    await for (final f in dir.list(followLinks: false)) {
      final id = p.basenameWithoutExtension(f.path);
      if (f is File && p.extension(f.path) == '.json' && _key.hasMatch(id)) {
        rows.add(MapEntry(await f.lastModified(), id));
      }
    }
    rows.sort((a, b) => b.key.compareTo(a.key));
    return rows.map((r) => r.value).toList();
  }

  Future<PromptSnapshot> revision(String revision) async {
    final doc =
        await _read(['history', '${_safeKey(revision)}.json']) ?? _bad('版本不存在');
    return _build(doc, doc);
  }

  Future<void> rollback(String id) =>
      _serial(() async => _commit((await revision(id))._overrides));
  Future<PromptSnapshot> forTask(String task) => _serial(() async {
    final path = ['pins', '${_safeKey(task)}.json'];
    final previous = await _read(path);
    if (previous != null) return _build(previous, previous);
    final snap = await current();
    await _write(path, snap._serialize());
    return snap;
  });
  // Only explicit user customizations; never copy runtime messages, memory,
  // files, environment, provider settings, pin snapshots or diagnostic events.
  Future<String> exportConfig() async {
    final snap = await current();
    final rows = <String, dynamic>{};
    for (final m in snap.modules.values.where(
      (m) => m.editable && m.mode != 'builtin',
    )) {
      if (_credential.hasMatch(m.custom)) _bad('模板含疑似凭据，导出前请移除');
      rows[m.id] = {
        'mode': m.mode,
        'content': m.custom,
        'baseVersion': m.config['baseVersion'],
      };
    }
    return const JsonEncoder.withIndent('  ').convert({
      'schemaVersion': 1,
      'packageVersion': snap.packageVersion,
      'modules': rows,
    });
  }

  static final _credential = RegExp(
    r'(-----BEGIN .{0,25}PRIVATE KEY-----|\bsk-[a-zA-Z0-9_-]{12,}|\bbearer\s+\S{8,}|(?:api[_-]?key|password|密码|密钥)\s*[:=：]\s*\S+)',
    caseSensitive: false,
  );
  Future<void> importConfig(String file) => _serial(() async {
    if (file.length > 1024 * 1024) _bad('导入内容过大');
    final obj = jsonDecode(file);
    if (obj is! _Json ||
        obj['schemaVersion'] != 1 ||
        obj['modules'] is! _Json) {
      _bad('导入格式不兼容');
    }
    final snap = await current();
    final values = <String, dynamic>{};
    for (final e in (obj['modules'] as _Json).entries) {
      final m = snap.modules[e.key];
      final v = e.value;
      if (m == null ||
          !m.editable ||
          v is! _Json ||
          !{'append', 'replace'}.contains(v['mode']) ||
          v['content'] is! String ||
          v['baseVersion'] is! String ||
          !_version.hasMatch(v['baseVersion'] as String) ||
          (v['content'] as String).length > 32768) {
        _bad('导入模块无效：${e.key}');
      }
      values[e.key] = {
        'mode': v['mode'],
        'content': v['content'],
        'baseVersion': v['baseVersion'],
        'baseText': m.text,
      };
    }
    await _commit(values);
  });
  Future<List<Map<String, dynamic>>> diagnostics(String key) async {
    final file = await _file(['diagnostics', '${_safeKey(key)}.jsonl']);
    if (!await file.exists()) return [];
    final rows = <Map<String, dynamic>>[];
    await for (final line
        in file
            .openRead()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      final value = jsonDecode(line) as _Json;
      rows.add({
        for (final k in [
          'time',
          'role',
          'session',
          'task',
          'run',
          'model',
          'packageVersion',
          'revision',
          'digest',
          'expertise',
          'skills',
        ])
          if (value.containsKey(k)) k: value[k],
      });
      if (rows.length > 200) rows.removeAt(0);
    }
    return rows.reversed.toList();
  }

  Future<void> trace(
    PromptSnapshot snapshot, {
    required String role,
    required String session,
    required String model,
    String? task,
    String? run,
    Iterable<String> selected = const [],
    required String rendered,
  }) => _serial(() async {
    final file = await _file([
      'diagnostics',
      '${_safeKey(task ?? session)}.jsonl',
    ]);
    await file.parent.create(recursive: true);
    await file.writeAsString(
      '${jsonEncode({'time': DateTime.now().toUtc().toIso8601String(), 'role': role, 'session': session, 'task': ?task, 'run': ?run, 'model': model, 'packageVersion': snapshot.packageVersion, 'revision': snapshot.revision, 'digest': _hash(rendered), 'expertise': selected.where((s) => s.startsWith('expertise:')).toList(), 'skills': selected.where((s) => s.startsWith('skill:')).toList()})}\n',
      mode: FileMode.append,
      flush: true,
    );
  });
}
