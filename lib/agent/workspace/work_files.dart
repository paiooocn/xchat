import 'package:crypto/crypto.dart';
import 'dart:convert';
import 'dart:io';

import 'package:llm_api/llm_api.dart' as llm;
import 'package:path/path.dart' as p;

import '../tools/builtin_tools.dart';
import '../tools/file_ops.dart';
import '../tools/path_guard.dart';

class WorkFiles {
  WorkFiles(
    this.root, {
    required this.valid,
    required this.before,
    required this.protected,
  });
  final String root;
  final bool Function() valid;
  final Future<void> Function(String tool) before;
  final List<String> protected;
  final evidence = <String>{};
  final listings = <String>{};
  final findings = <String>{};
  final stats = <String>[];
  static const creationDescriptions = {
    'create_directory': '审批后新建项目子目录，父目录必须存在',
    'create_text_file': '审批后新建 .md 或 .txt 文件，最多 64 KiB，不能覆盖',
  };
  static const descriptions = {
    'list_dir': '列出相对目录下的可见文件与目录',
    'glob': '用 glob 搜索可读文本路径，如 **/*.dart',
    'read_file': '直接读取项目中文件的原文，供模型理解、编辑或核对具体内容，可按行分页',
    'grep_file': '按字面文本检索，返回文件路径、行号和节选',
    'file_stats': '精确统计指定文件或 glob 范围的行数、Unicode 字符数、字节和字面词出现次数',
  };
  static const _extensions = {
    'dart',
    'py',
    'js',
    'jsx',
    'ts',
    'tsx',
    'mjs',
    'cjs',
    'vue',
    'java',
    'go',
    'rs',
    'c',
    'h',
    'cpp',
    'cs',
    'hpp',
    'kt',
    'swift',
    'rb',
    'php',
    'sh',
    'sql',
    'html',
    'css',
    'scss',
    'xml',
    'md',
    'mdx',
    'txt',
    'rst',
    'json',
    'jsonl',
    'yml',
    'yaml',
    'toml',
    'csv',
    'tsv',
    'log',
    'ini',
    'gradle',
    'properties',
    'tex',
    'org',
    'adoc',
  };
  static bool _text(String name) =>
      _extensions.contains(
        p.extension(name).toLowerCase().replaceFirst('.', ''),
      ) ||
      {
        'readme',
        'license',
        'makefile',
        'dockerfile',
      }.contains(p.basename(name).toLowerCase());
  static bool _visible(String part) {
    final name = part.toLowerCase();
    return name.isNotEmpty &&
        !name.startsWith('.') &&
        part.trim() == part &&
        !name.endsWith('.') &&
        !RegExp(r'[\\/:\x00-\x1f]').hasMatch(part) &&
        !{
          'node_modules',
          'build',
          'dist',
          'vendor',
          'target',
          'coverage',
          '__pycache__',
          'id_rsa',
          'id_ed25519',
          'config.json',
          'local.properties',
        }.contains(name) &&
        !RegExp(
          r'credential|secret|password|private[_-]?key|api[_-]?key|^env\.|^token\.|^auth\.|^service.account',
        ).hasMatch(name);
  }

  void _check() {
    if (!valid()) throw StateError('任务已停止或要求发生变化');
  }

  bool _excluded(String path) =>
      protected.any((x) => p.equals(x, path) || p.isWithin(x, path));
  Future<String> resolve(String relative, {bool dir = false}) async {
    _check();
    if (!p.equals(await Directory(root).resolveSymbolicLinks(), root) ||
        _excluded(root)) {
      throw StateError('不能访问内部数据目录');
    }
    if (dir && relative == '.') return root;
    final parts = relative.split('/');
    if (parts.any((e) => !_visible(e)) || p.isAbsolute(relative)) {
      throw const FormatException('仅支持项目内可见的相对路径');
    }
    var current = root;
    for (var i = 0; i < parts.length; i++) {
      current = p.join(current, parts[i]);
      final type = await FileSystemEntity.type(current, followLinks: false);
      if (_excluded(current) ||
          type !=
              (i < parts.length - 1 || dir
                  ? FileSystemEntityType.directory
                  : FileSystemEntityType.file)) {
        throw const FormatException('路径不可用或包含链接');
      }
    }
    final real = await File(current).resolveSymbolicLinks();
    if (!p.equals(current, real) ||
        !p.isWithin(root, real) ||
        (!dir && !_text(current))) {
      throw const FormatException('仅支持范围内的普通文本文件');
    }
    return PathGuard(root).resolveReal(current);
  }

  final _sources = <String, String>{};
  static String? reportName(String text) {
    if (RegExp(
      '不|勿|禁止|只读|仅供|不要|取消|拒绝|别|never|do not',
      caseSensitive: false,
    ).hasMatch(text)) {
      return null;
    }
    final name = RegExp(
      r'(?:导出|保存|写入|新建)(?:报告)?(?:为|到|至)?\s*([a-zA-Z0-9_一-龥-]{1,80}\.(?:md|txt))[。！]?\s*$',
    ).firstMatch(text)?.group(1);
    if (name == null ||
        RegExp(
          r'^(con|nul|prn|aux|com\d|lpt\d)\.',
          caseSensitive: false,
        ).hasMatch(name)) {
      return null;
    }
    return name;
  }

  /// Build the exact proposed edit before asking the user. _read pins the
  /// source digest; applyEdit rechecks it inside the project's write lock.
  Future<({String path, String before, String after, String expected})> previewEdit(
      String path, String before, String after) async {
    if (before.isEmpty || before == after || utf8.encode(before).length + utf8.encode(after).length > 65536) {
      throw const FormatException('需要非空、不同且不超过 64 KiB 的替换片段');
    }
    final original = (await _read(path)).text;
    if (before.allMatches(original).length != 1) throw StateError('原文没有唯一匹配，未作修改');
    return (path:path, before:before, after:after, expected:_sources[path]!);
  }

  Future<void> applyEdit(({String path, String before, String after, String expected}) edit) async {
    final path = await resolve(edit.path);
    final file = File(path);
    final original = (await _read(edit.path)).text;
    if (_sources[edit.path] != edit.expected || edit.before.allMatches(original).length != 1) {
      throw StateError('审批后原文已变化，未作修改');
    }
    final bytes = utf8.encode(original.replaceFirst(edit.before, edit.after));
    if (bytes.length > 2 * 1024 * 1024) throw StateError('修改后超过 2 MiB');
    final stage = await file.parent.createTemp('.xchat-edit-');
    try {
      final next = await file.copy(p.join(stage.path, 'next'));
      await next.writeAsBytes(bytes, flush:true);
      await resolve(edit.path);
      _check();
      if (file.lengthSync() > 2 * 1024 * 1024 ||
          sha256.convert(file.readAsBytesSync()).toString() != edit.expected) {
        throw StateError('审批后文件已变化，未作修改');
      }
      next.renameSync(path);
      _sources[edit.path] = sha256.convert(bytes).toString();
      evidence.add(edit.path);
    } finally {
      if (await stage.exists()) await stage.delete(recursive:true);
    }
  }

  Future<bool> unchanged() async {
    for (final entry in _sources.entries) {
      final file = File(await resolve(entry.key));
      if (await file.length() > 2 * 1024 * 1024 ||
          sha256.convert(await file.readAsBytes()).toString() != entry.value) {
        return false;
      }
    }
    return _sources.isNotEmpty;
  }

  // The parent must already exist. Never create missing ancestors or follow links.
  Future<String> createEntry(String path, {String? content}) async {
    final parts = path.split('/');
    final name = parts.removeLast();
    if (!_visible(name) ||
        !RegExp(r'^[a-zA-Z0-9_一-龥 -]{1,80}(?:\.(?:md|txt))?$').hasMatch(name) ||
        RegExp(
          r'^(con|nul|prn|aux|com\d|lpt\d)(\.|$)',
          caseSensitive: false,
        ).hasMatch(name) ||
        (content != null &&
            (!name.contains('.') || utf8.encode(content).length > 65536)) ||
        parts.any((part) => !_visible(part))) {
      throw const FormatException('请使用可见相对路径，文本限 .md 或 .txt，最多 64 KiB');
    }
    final parent = await resolve(
      parts.isEmpty ? '.' : parts.join('/'),
      dir: true,
    );
    final target = p.join(parent, name);
    _check();
    if (_excluded(target) ||
        !p.equals(Directory(parent).resolveSymbolicLinksSync(), parent) ||
        FileSystemEntity.typeSync(target, followLinks: false) !=
            FileSystemEntityType.notFound) {
      throw StateError('目标已存在或路径不可用');
    }
    if (content == null) {
      Directory(target).createSync();
    } else {
      _createText(target, content);
    }
    return jsonEncode({'created': path});
  }

  void createReport(String name, String content) {
    _check();
    if (reportName('保存为 $name') != name ||
        _excluded(root) ||
        !p.equals(Directory(root).resolveSymbolicLinksSync(), root)) {
      throw StateError('报告路径不可用');
    }
    _createText(p.join(root, name), content);
  }

  void _createText(String target, String content) {
    final file = File(target);
    file.createSync(exclusive: true);
    if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        !p.equals(file.resolveSymbolicLinksSync(), file.path) ||
        file.lengthSync() != 0) {
      throw StateError('目标文件已改变');
    }
    file.writeAsStringSync(content, mode: FileMode.append, flush: true);
  }

  Future<({String text, int size})> _read(String name) async {
    final path = await resolve(name);
    final file = File(path);
    if (await file.length() > 2 * 1024 * 1024) {
      throw const FormatException('单文件超过 2 MiB');
    }
    final bytes = await file.readAsBytes();
    if (bytes.contains(0)) throw const FormatException('非文本文件');
    _check();
    final text = utf8.decode(bytes);
    await resolve(name);
    final digest = sha256.convert(bytes).toString();
    if (_sources.putIfAbsent(name, () => digest) != digest) {
      throw StateError('读取期间文件发生变化');
    }
    return (text: text, size: bytes.length);
  }

  String _relative(String path) =>
      p.relative(path, from: root).split(p.separator).join('/');
  Future<List<String>> _files(String pattern) async {
    if (pattern.isEmpty ||
        pattern.length > 128 ||
        '*'.allMatches(pattern).length > 6) {
      throw const FormatException('匹配模式为空或过于复杂');
    }
    final match = globToRegExp(pattern);
    final pending = ['.'];
    final files = <String>[];
    var scanned = 0;
    while (pending.isNotEmpty) {
      final dir = await resolve(pending.removeLast(), dir: true);
      await for (final item in Directory(dir).list(followLinks: false)) {
        _check();
        if (++scanned > 10000) throw StateError('目录过大，请缩小工作范围');
        if (!_visible(p.basename(item.path)) || _excluded(item.path)) continue;
        final rel = _relative(item.path);
        if (item is Directory) pending.add(rel);
        if (item is File && _text(item.path) && match.hasMatch(rel)) {
          files.add(rel);
        }
      }
    }
    files.sort();
    return files;
  }

  Future<String> execute(String tool, Map<String, Object?> args) async {
    _check();
    await before(tool);
    return _executeAuthorized(tool, args);
  }

  Future<String> _executeAuthorized(String tool, Map<String, Object?> args) async {
    _check();
    final path = args['path'] as String?;
    if (path != null && (tool == 'glob' || args['pattern'] != null)) {
      throw const FormatException('请单独指定 path 或 pattern');
    }
    if (tool == 'list_dir') {
      final folder = path ?? '.';
      final items = <String>[];
      await for (final item in Directory(
        await resolve(folder, dir: true),
      ).list(followLinks: false)) {
        _check();
        if (item is Link ||
            !_visible(p.basename(item.path)) ||
            _excluded(item.path)) {
          continue;
        }
        if (item is Directory || _text(item.path)) {
          items.add('${_relative(item.path)}${item is Directory ? "/" : ""}');
        }
        if (items.length > 300) break;
      }
      items.sort();
      listings.add(folder);
      return jsonEncode({
        'entries': items.take(300).toList(),
        'truncated': items.length > 300,
      });
    }
    if (tool == 'read_file') {
      if (path == null) throw const FormatException('缺少 path');
      final data = (await _read(path)).text;
      final start = args['start_line'] as int? ?? 1;
      if (start < 1 || start > data.split('\n').length) {
        throw const FormatException('起始行越界');
      }
      final result = BuiltinTools.textPage(
        path,
        data,
        maxChars: 12000,
        startLine: start,
        endLine: args['end_line'] as int?,
      ).body;
      _check();
      evidence.add('$path:$start');
      return result;
    }
    final query = args['query'] as String? ?? '';
    if (query.length > 200 || tool == 'grep_file' && query.isEmpty) {
      throw const FormatException('检索词需为 1–200 字符');
    }
    final files = path != null
        ? [path]
        : await _files(args['pattern'] as String? ?? '**/*');
    if (tool == 'glob') {
      listings.add(args['pattern'] as String? ?? '**/*');
      return jsonEncode({
        'matches': files.take(200).toList(),
        'total': files.length,
      });
    }
    if (files.length > 500) throw StateError('匹配超过 500 个文件，请指定更精确的 pattern');
    var bytes = 0, lines = 0, chars = 0, hits = 0;
    final excerpts = <String>[];
    final sources = <String>[];
    for (final name in files) {
      final snapshot = await _read(name);
      final data = snapshot.text;
      bytes += snapshot.size;
      if (bytes > 16 * 1024 * 1024) throw StateError('超过 16 MiB，请缩小范围');
      chars += data.runes.length;
      if (query.isNotEmpty) hits += query.allMatches(data).length;
      var number = 0;
      for (final line in const LineSplitter().convert(data)) {
        number++;
        if (tool == 'grep_file' &&
            line.contains(query) &&
            excerpts.length < 30) {
          final ref = '$name:$number';
          sources.add(ref);
          final start = (line.indexOf(query) - 90).clamp(0, line.length);
          excerpts.add(
            '$ref ${line.substring(start, (start + 320).clamp(start, line.length))}',
          );
        }
      }
      lines += number;
    }
    if (tool == 'grep_file') {
      evidence.addAll(sources);
      findings.add('“$query” · ${files.length} 个文件，$hits 处匹配');
      return jsonEncode({
        'hits': hits,
        'searched': files.length,
        'excerpts': excerpts,
      });
    }
    if (tool != 'file_stats' || files.isEmpty) throw StateError('没有可统计的文件');
    evidence.addAll(files);
    final result = {
      'files': files.length,
      'lines': lines,
      'characters': chars,
      'bytes': bytes,
      if (query.isNotEmpty) 'occurrences': hits,
    };
    stats.add(
      '${files.length} 个文件 · $lines 行 · $chars 字符 · $bytes 字节${query.isEmpty ? "" : " · “$query” $hits 次"}',
    );
    return jsonEncode(result);
  }

  List<llm.LlmTool> tools(
    Iterable<String> selected,
    Future<String> Function(Future<String> Function()) guard,
  ) => [
    for (final tool in descriptions.keys.where(selected.contains))
      llm.FunctionTool(
        name: tool,
        description: descriptions[tool]!,
        parameters: llm.objectSchema(
          properties: {
            if (tool != 'glob')
              'path': llm.stringSchema(description: '相对路径，目录默认 .'),
            if (['glob', 'file_stats', 'grep_file'].contains(tool))
              'pattern': llm.stringSchema(description: 'glob 文件范围，和 path 二选一'),
            if (['file_stats', 'grep_file'].contains(tool))
              'query': llm.stringSchema(description: '区分大小写，非重叠字面匹配'),
            if (tool == 'read_file') ...{
              'start_line': llm.integerSchema(minimum: 1),
              'end_line': llm.integerSchema(minimum: 1),
            },
          },
          required: switch (tool) {
            'read_file' => ['path'],
            'grep_file' => ['query'],
            'glob' => ['pattern'],
            _ => [],
          },
        ),
        handler: (args) async {
          _check();
          await before(tool); // never hold a project lock across a human prompt
          return guard(() => _executeAuthorized(tool, args));
        },
      ),
  ];
}
