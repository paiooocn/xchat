import 'dart:io';

import 'package:path/path.dart' as p;

class ProjectFiles {
  const ProjectFiles(this.root);
  final String root;
  static const builtins = {'.memory', '.tmp', '.saved'};

  Future<Directory> directory(String relative, {bool create = true}) async {
    if (root.trim().isEmpty || !p.isAbsolute(root)) {
      throw const FormatException('项目目录无效');
    }
    var dir = Directory(root);
    for (final part in relative.replaceAll('\\', '/').split('/')) {
      _validate(part);
      dir = Directory(p.join(dir.path, part));
      final type = await FileSystemEntity.type(dir.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        if (create) await dir.create(recursive: true);
      } else if (type != FileSystemEntityType.directory) {
        throw const FormatException('目录不能是文件或链接');
      }
    }
    return dir;
  }

  static void _validate(String part) {
    if (part.trim().isEmpty ||
        part.endsWith('.') ||
        part.endsWith(' ') ||
        RegExp(r'[<>:"/\\|?*\x00-\x1f]').hasMatch(part)) {
      throw const FormatException('请使用有效的项目相对路径和文件名');
    }
  }

  Future<void> initialize() async {
    for (final name in ['.tmp', '.saved']) {
      try {
        await directory(name);
      } on FileSystemException {
        // Read-only projects remain usable. Report failures on actual use.
      } on FormatException {
        // Leave existing links or conflicting files untouched.
      }
    }
  }

  Future<List<String>> prompts() async {
    final dir = await directory('.saved', create: false);
    final names = <String>[];
    if (await dir.exists()) {
      await for (final entry in dir.list(followLinks: false)) {
        if (entry is File && entry.path.toLowerCase().endsWith('.md')) {
          names.add(p.basename(entry.path));
        }
      }
    }
    return names..sort();
  }

  Future<File> _savedFile(String name) async {
    _validate(name);
    final dir = await directory('.saved', create: false);
    final path = p.join(dir.path, name);
    if (!name.toLowerCase().endsWith('.md') ||
        await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FormatException('提示词文件不存在或为链接');
    }
    return File(path);
  }

  Future<String> read(String name) async =>
      (await _savedFile(name)).readAsString();

  Future<void> append(String name, String text) async {
    final file = await _savedFile(name);
    final separator = await file.length() == 0 ? '' : '\n\n';
    await file.writeAsString('$separator$text', mode: FileMode.append);
  }

  Future<String> save(String folder, String name, String text) async {
    _validate(name);
    if (!name.toLowerCase().endsWith('.md')) name += '.md';
    final dir = await directory(folder);
    final file = File(p.join(dir.path, name));
    try {
      await file.create(exclusive: true);
    } on PathExistsException {
      throw const FormatException('文件已存在，请换一个文件名');
    }
    await file.writeAsString(text);
    return file.path;
  }
}
